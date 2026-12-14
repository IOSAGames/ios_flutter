import 'dart:async';
import 'dart:io';

import 'package:dart_eval/dart_eval.dart' show Runtime;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/app/app.dart';
import 'package:ios_flutter/app/home_page.dart';
import 'package:ios_flutter/app/splash_page.dart';
import 'package:ios_flutter/services/music_service.dart';
import 'package:ios_flutter/services/platform_manager.dart';
import 'package:ios_flutter/services/webview_service.dart';
import 'package:ios_flutter/src/evc/host_bridge.dart';
import 'package:ios_flutter/src/evc/runtime.dart';
import 'package:ios_flutter/src/host_channel.dart';
import 'package:material_ui/material_ui.dart';

import '../tool/build_platform.dart' as build;

class _ControlledManager extends PlatformManager {
  final pending = Completer<PlatformResult>();
  int starts = 0;

  @override
  Future<PlatformResult> initialize() {
    starts++;
    return pending.future;
  }
}

class _StalledClient extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    return _NeverResponds();
  }
}

class _NeverResponds extends Fake implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      Completer<HttpClientRequest>().future;

  @override
  void close({bool force = false}) {}
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);

  tearDown(() {
    messenger.setMockMethodCallHandler(hostChannel, null);
    MusicService.instance.setPlaybackRequested(false);
  });

  test('the module sees only the declared host capabilities', () {
    final runtime = Runtime(Uint8List(0).buffer);
    expect(
      RunnerHost(runtime).capabilities.keys,
      unorderedEquals([
        'requestTrackingAuthorization',
        'initializeFacebook',
        'presentWebPage',
        'registerPostMessage',
        'pauseHostMusic',
        'resumeHostMusic',
      ]),
    );
  });

  test(
    'the application assets contain no platform sources or hot-update modules',
    () async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final bundled = manifest.listAssets().where(
        (path) =>
            path.startsWith('platform/') ||
            path.startsWith('platform_app/') ||
            path.startsWith('platform_hot/') ||
            path.startsWith('packages/app_platform/') ||
            path.endsWith('.evc') ||
            path.endsWith('.qjs'),
      );
      expect(bundled, isEmpty);
    },
  );

  for (final result in PlatformResult.values) {
    testWidgets('host starts exactly once after $result', (tester) async {
      final platform = _ControlledManager();
      final hostReady = Completer<void>();
      int hostStarts = 0;
      await tester.pumpWidget(
        MainApp(
          platform: platform,
          startHost: () {
            hostStarts++;
            return hostReady.future;
          },
        ),
      );
      expect(find.byType(SplashPage), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(HomePage), findsNothing);
      expect(hostStarts, 0);
      platform.pending.complete(result);
      await tester.pump();
      expect(hostStarts, 1);
      expect(find.byType(SplashPage), findsOneWidget);
      hostReady.complete();
      await tester.pumpAndSettle();
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(minutes: 1));
      expect(platform.starts, 1);
      expect(hostStarts, 1);
    });
  }

  testWidgets('iOS without a URL skips the download and ATT', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      calls.add(call.method);
      return {'PlatformPatchURL': ''};
    });
    await tester.pumpWidget(const MainApp());
    await tester.pumpAndSettle();
    expect(calls, ['getRunnerConfiguration']);
    expect(find.byType(HomePage), findsOneWidget);
  }, variant: ios);

  testWidgets('a failed configuration bridge cannot block host startup', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      hostChannel,
      (call) async => throw PlatformException(code: 'unavailable'),
    );
    await tester.pumpWidget(const MainApp());
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
  }, variant: ios);

  testWidgets('non-iOS starts the host without a channel call', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      calls.add(call.method);
      return null;
    });
    await tester.pumpWidget(const MainApp());
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.byType(HomePage), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('stalled downloads time out at 5 s and retry after exactly 1 s', (
    tester,
  ) async {
    final network = _StalledClient();
    messenger.setMockMethodCallHandler(
      hostChannel,
      (call) async => {'PlatformPatchURL': 'http://localhost/test.evc'},
    );
    final manager = PlatformManager();
    addTearDown(manager.dispose);
    final launch = HttpOverrides.runWithHttpOverrides(
      manager.initialize,
      network,
    );
    await tester.pump();
    for (int i = 1; i <= 3; i++) {
      expect(network.attempts, i);
      await tester.pump(const Duration(seconds: 5));
      if (i < 3) {
        await tester.pump(const Duration(milliseconds: 999));
        expect(network.attempts, i);
        await tester.pump(const Duration(milliseconds: 1));
      }
    }
    expect(await launch, PlatformResult.downloadFailed);
    expect(await manager.initialize(), PlatformResult.downloadFailed);
    expect(network.attempts, 3);
  }, variant: ios);

  testWidgets('host browser has a close control and no platform hooks', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      calls.add(call);
      return null;
    });
    await WebViewService.open(url: 'https://example.test/privacy');
    expect(calls.single.method, 'presentHostWebPage');
    expect(calls.single.arguments, {
      'url': 'https://example.test/privacy',
      'showCloseButton': true,
    });
  }, variant: ios);

  test(
    'music pause survives player setup and cannot override host preferences',
    () async {
      final music = MusicService.instance;
      final bridge = RunnerHost(Runtime(Uint8List(0).buffer));
      final capabilities = bridge.capabilities;
      await capabilities['pauseHostMusic']!();
      music.setPlaybackRequested(true);
      expect(music.shouldPlay.value, isFalse);
      await capabilities['resumeHostMusic']!();
      expect(music.shouldPlay.value, isTrue);
      await capabilities['pauseHostMusic']!();
      music.setPlaybackRequested(false);
      await capabilities['resumeHostMusic']!();
      expect(music.shouldPlay.value, isFalse);
      await capabilities['pauseHostMusic']!();
      music.setPlaybackRequested(true);
      bridge.close();
      expect(music.shouldPlay.value, isTrue);
    },
  );

  group('module budget', () {
    late List<int> bytes;
    setUpAll(() {
      bytes = build.compilePlatform({
        'main.dart': """
Future<void> initialization(Map host, Map configuration) async {
  await host['requestTrackingAuthorization']();
  await host['pauseHostMusic']();
  await host['initializeFacebook']('1234567890', 'client-token');
  await host['presentWebPage']('https://example.test', {}, '');
}
""",
      });
    });
    testWidgets('waiting for ATT is free, then expiration revokes callbacks', (
      tester,
    ) async {
      final att = Completer<int>();
      final facebook = Completer<void>();
      final calls = <String>[];
      messenger.setMockMethodCallHandler(hostChannel, (call) async {
        calls.add(call.method);
        if (call.method == 'requestTrackingAuthorization') return att.future;
        if (call.method == 'initializeFacebook') await facebook.future;
        return null;
      });
      final module = PlatformModule.load(bytes, {});
      addTearDown(module.dispose);
      final result = expectLater(
        module.initialization(),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump(const Duration(minutes: 1));
      expect(calls, ['requestTrackingAuthorization']);
      att.complete(2);
      await tester.pump();
      expect(calls.last, 'initializeFacebook');
      expect(MusicService.instance.pausedByPlatform, isTrue);
      await tester.pump(const Duration(seconds: 14));
      expect(MusicService.instance.pausedByPlatform, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await result;
      expect(MusicService.instance.pausedByPlatform, isFalse);
      facebook.complete();
      await tester.pump();
      expect(calls, ['requestTrackingAuthorization', 'initializeFacebook']);
    }, variant: ios);
  });
}
