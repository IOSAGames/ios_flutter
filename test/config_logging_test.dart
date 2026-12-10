import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ios_flutter/src/quickjs/host_bridge.dart' show hostChannel;
import 'package:ios_flutter/src/quickjs/runtime.dart';

import '../tool/build_platform.dart' as build;
import 'fixtures/reference_cipher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> logs;
  late List<http.Request> requests;

  setUp(() {
    logs = [];
    requests = [];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = original);
  });

  Future<void> launch(
    http.Response reply, {
    bool enableLog = true,
    String scheme = 'https',
    Map<String, String> runner = const {},
    http.Client Function()? clientFactory,
  }) async {
    final sources = build.readPlatformSources();
    sources['main.js'] = sources['main.js']!.replaceFirst(
      RegExp("const appAddress = '[^']+';"),
      "const appAddress = '$scheme://example.test';",
    );
    await http.runWithClient(
      () async {
        final module = await PlatformModule.load(
          build.bundlePlatform(sources),
          {...runner, 'EnableDebugLog': enableLog.toString()},
        );
        try {
          await module.initialization();
        } finally {
          await module.dispose();
        }
      },
      clientFactory ??
          () => MockClient((request) async {
            requests.add(request);
            return reply;
          }),
    );
  }

  test(
    'a rejected config POST still initializes Facebook and presents TestUserID',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(hostChannel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(hostChannel, null));
      await launch(
        http.Response('', 200),
        runner: const {
          'FacebookAppID': '111111111111',
          'FacebookClientToken': 'local-test-token',
          'TestUserID': 'https://web.example/test.html',
        },
        clientFactory: () => MockClient((request) async {
          requests.add(request);
          throw StateError('HTTP client is unavailable');
        }),
      );
      expect(requests, hasLength(1));
      expect(
        logs,
        containsAllInOrder([
          contains('config 请求体'),
          allOf(
            contains('config 发送 POST 失败'),
            contains('HTTP client is unavailable'),
          ),
          contains('凭据来源为 Info.plist'),
        ]),
      );
      expect(calls.map((call) => call.method), [
        'getDeviceInfo',
        'initializeFacebook',
        'presentWebPage',
      ]);
      expect(calls.last.arguments['url'], 'https://web.example/test.html');
      expect(logs.join(), isNot(contains('local-test-token')));
    },
  );

  test(
    'logs config parameters, wire bodies and redacted decoded fields',
    () async {
      final config = jsonEncode({
        'platform_token': 'secret-value',
        'player_info_1': '测试',
      });
      final encrypted = AesCbc.encrypt(
        'ios-platform-api-v2',
        jsonEncode(config),
      );
      final body = jsonEncode({'data': 'v2:$encrypted'});
      await launch(http.Response(body, 200));
      final request = requests.single;
      final payload = jsonDecode(request.body)['payload'] as String;
      final params = AesCbc.decrypt(
        'ios-platform-api-v2',
        payload.substring(3),
      );
      expect(logs, contains('[platform] POST ${request.url} 请求参数 $params'));
      expect(logs, contains('[platform] config 请求体 ${request.body}'));
      expect(logs, contains('[platform] config HTTP 200 返回体 $body'));
      final decoded = logs.singleWhere((line) => line.contains('config 解密返回体'));
      expect(decoded, contains('"platform_token":"[REDACTED]"'));
      expect(decoded, contains('"player_info_1":"测试"'));
      expect(logs.last, contains('Facebook SDK 跳过初始化'));
      expect(logs.join(), isNot(contains('secret-value')));
    },
  );

  test(
    'sends config over HTTP and distinguishes unsupported schemes',
    () async {
      await launch(http.Response('Service unavailable', 503), scheme: 'http');
      expect(
        requests.single.url.toString(),
        'http://example.test/platform/config',
      );
      expect(
        logs,
        contains('[platform] config HTTP 503 返回体 Service unavailable'),
      );
      await launch(http.Response('', 200), scheme: 'ftp');
      expect(requests, hasLength(1));
      expect(
        logs,
        contains(
          '[platform] config 传输失败（无可用响应体） Expected an HTTP or HTTPS URL',
        ),
      );
    },
  );

  test(
    'reports Facebook credential source and the native call outcome',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final ids = <String>[];
      messenger.setMockMethodCallHandler(hostChannel, (call) async {
        if (call.method == 'initializeFacebook') {
          final id = call.arguments['appId'] as String;
          ids.add(id);
          if (id == '222222222222') {
            throw PlatformException(code: 'native_error');
          }
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(hostChannel, null));

      final encrypted = AesCbc.encrypt(
        'ios-platform-api-v2',
        jsonEncode({
          'platform_id': '111111111111',
          'platform_token': 'remote-secret-token',
        }),
      );
      await launch(http.Response(jsonEncode({'data': 'v2:$encrypted'}), 200));
      expect(
        logs,
        containsAllInOrder([
          '[platform] Facebook SDK 开始初始化，凭据来源为 config',
          '[platform] Facebook SDK 原生初始化调用已完成',
        ]),
      );
      expect(logs.join(), isNot(contains('remote-secret-token')));

      logs.clear();
      const local = {
        'FacebookAppID': '222222222222',
        'FacebookClientToken': 'local-secret-token',
      };
      await launch(http.Response('', 503), runner: local);
      expect(
        logs,
        containsAllInOrder([
          '[platform] Facebook SDK 开始初始化，凭据来源为 Info.plist',
          '[platform] Facebook SDK 初始化失败（native_error）',
        ]),
      );
      expect(logs.join(), isNot(contains('local-secret-token')));
      expect(logs.join(), isNot(contains('调用已完成')));

      logs.clear();
      await launch(http.Response('', 503), runner: local, enableLog: false);
      expect(ids, ['111111111111', '222222222222', '222222222222']);
      expect(logs, isEmpty);
    },
  );

  test(
    'logging disabled sends the request without printing API data',
    () async {
      await launch(http.Response('', 204), enableLog: false);
      expect(requests, hasLength(1));
      expect(logs, isEmpty);
    },
  );
}
