import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/host_api.dart' show hostChannel;
import 'package:ios_flutter/main.dart';
import 'package:ios_flutter/platform_runtime.dart';

import '../platform/webview_settings.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(hostChannel, null));

  test(
    'bundled bytecode initializes once and forwards explicit events',
    () async {
      final platform = PlatformRuntime(appId: '123', clientToken: 'test-token');
      const parameters = {'screen': 'home', 'visits': 3, 'value': 2.5};
      await Future.wait([
        platform.initializeFacebook(),
        platform.logFacebookEvent('example_event', parameters),
      ]);
      expect(calls.map((call) => call.method), [
        'initializeFacebook',
        'logFacebookEvent',
      ]);
      expect(calls.first.arguments, {
        'appId': '123',
        'clientToken': 'test-token',
      });
      expect(calls.last.arguments, {
        'name': 'example_event',
        'parameters': parameters,
      });
    },
  );

  test('missing Facebook configuration leaves the browser usable', () async {
    final platform = PlatformRuntime(appId: '123', clientToken: '');
    await expectLater(
      platform.logFacebookEvent('example_event', {}),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'facebook_not_configured',
        ),
      ),
    );
    await platform.openFullScreenWebView();
    expect(calls.single.method, 'openWebView');
    expect(calls.single.arguments, {
      'url': webViewUrl,
      'settings': webViewSettings,
    });
  });

  testWidgets('home button presents once for rapid taps and logs no event', (
    tester,
  ) async {
    final presentation = Completer<void>();
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      calls.add(call);
      if (call.method == 'openWebView') await presentation.future;
      return null;
    });
    // Serve the real bytecode on the widget test's clock.
    final bytecode = await tester.runAsync(
      () => rootBundle.load('assets/platform.evc'),
    );
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(Uint8List.sublistView(message!));
      return key == 'assets/platform.evc'
          ? bytecode
          : messenger.delegate.send('flutter/assets', message);
    });
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    final platform = PlatformRuntime(appId: '123', clientToken: 'test-token');
    await tester.pumpWidget(MainApp(platform: platform));
    final button = find.text('打开全屏网页');
    await tester.tap(button);
    await tester.tap(button);
    await tester.pump();
    expect(calls.map((call) => call.method), [
      'initializeFacebook',
      'openWebView',
    ]);
    expect(calls.last.arguments, {
      'url': webViewUrl,
      'settings': webViewSettings,
    });
    presentation.complete();
    await tester.pumpAndSettle();
  });
}
