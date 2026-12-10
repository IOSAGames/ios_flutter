import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
          {'EnableDebugLog': enableLog.toString()},
        );
        try {
          await module.initialization();
        } finally {
          await module.dispose();
        }
      },
      () => MockClient((request) async {
        requests.add(request);
        return reply;
      }),
    );
  }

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
      expect(logs.last, contains('"platform_token":"[REDACTED]"'));
      expect(logs.last, contains('"player_info_1":"测试"'));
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
      expect(logs.last, contains('HTTP 503 返回体 Service unavailable'));
      await launch(http.Response('', 200), scheme: 'ftp');
      expect(requests, hasLength(1));
      expect(logs.last, contains('传输失败（无可用响应体） Expected an HTTP or HTTPS URL'));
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
