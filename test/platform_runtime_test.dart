import 'dart:async';

import 'package:dart_eval/dart_eval.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/main.dart' as app;
import 'package:ios_flutter/src/evc/host_bridge.dart';
import 'package:material_ui/material_ui.dart';

const channel = MethodChannel('ios_flutter/host');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('the module can call only the Facebook and WebView host primitives', () {
    final runtime = Runtime(Uint8List(0).buffer);
    expect(
      RunnerHost(runtime).capabilities.keys,
      unorderedEquals([
        'initializeFacebook',
        'presentWebPage',
        'registerPostMessage',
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
            path.startsWith('packages/app_platform/') ||
            path.endsWith('.evc') ||
            path.endsWith('.qjs'),
      );
      expect(bundled, isEmpty);
    },
  );

  testWidgets('HomePage is blank and mounting it does not start platform', (
    tester,
  ) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const app.MainApp());
    await tester.pumpAndSettle();
    expect(find.byType(app.HomePage), findsOneWidget);
    expect(find.byType(Text), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(calls, isEmpty);
  });

  testWidgets('iOS awaits ATT and skips the download for an empty URL', (
    tester,
  ) async {
    final att = Completer<int>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestTrackingAuthorization':
          return att.future;
        case 'getRunnerConfiguration':
          return {'PlatformPatchURL': ''};
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final launched = app.main();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method), ['requestTrackingAuthorization']);
    expect(find.byType(app.HomePage), findsOneWidget);
    att.complete(2); // Denied still completes startup.
    await tester.pumpAndSettle();
    await launched;
    expect(calls.map((c) => c.method), [
      'requestTrackingAuthorization',
      'getRunnerConfiguration',
    ]);
    expect(find.byType(Text), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
