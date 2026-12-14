import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/src/evc/runtime.dart';

import '../tool/build_platform.dart' as build;
import '../tool/sync_ios_config.dart' show updatePlatformSource;
import 'fixtures/reference_cipher.dart';

class _LoopbackNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

void main() {
  const channel = MethodChannel('ios_flutter/host');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late HttpServer server;
  late List<int> program;
  late int status;
  String? responseBody;
  late List<String> logs;
  late List<({Uri url, String body})> requests;
  late List<MethodCall> calls;

  List<int> compile(String address) {
    final sources = build.readPlatformSources();
    sources['main.dart'] = updatePlatformSource(
      sources['main.dart']!,
      appAddress: address,
      appChannel: 'test',
    );
    return build.compilePlatform(sources);
  }

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    program = compile('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      requests.add((
        url: request.requestedUri,
        body: await utf8.decoder.bind(request).join(),
      ));
      final body = responseBody;
      if (body == null) {
        // Close the connection before a single response header reaches the VM.
        (await request.response.detachSocket(writeHeaders: false)).destroy();
      } else {
        request.response.statusCode = status;
        request.response.add(utf8.encode(body));
        await request.response.close();
      }
    });
  });
  tearDownAll(() => server.close(force: true));

  setUp(() {
    logs = [];
    requests = [];
    calls = [];
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'initializeFacebook' &&
          call.arguments['appId'] == '222222222222') {
        throw PlatformException(code: 'native_error');
      }
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
  });

  Future<void> launch(
    String? body, {
    int statusCode = 200,
    bool enableLog = true,
    Map<String, String> runner = const {},
    List<int>? bytecode,
  }) async {
    responseBody = body;
    status = statusCode;
    await HttpOverrides.runWithHttpOverrides(() async {
      final module = PlatformModule.load(bytecode ?? program, {
        ...runner,
        'EnableDebugLog': enableLog.toString(),
        'language': 'zh-CN',
        'region': 'CN',
        'timezone': 'Local',
        'offsetMinutes': '330',
      });
      try {
        await runZoned(
          module.initialization,
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, message) => logs.add(message),
          ),
        );
      } finally {
        await module.dispose();
      }
    }, _LoopbackNetwork());
  }

  test(
    'a failed config POST still initializes Facebook and presents TestUserID',
    () async {
      await launch(
        null,
        runner: const {
          'FacebookAppID': '111111111111',
          'FacebookClientToken': 'local-test-token',
          'TestUserID': 'https://web.example/test.html',
        },
      );
      expect(requests, hasLength(1));
      expect(
        logs,
        containsAllInOrder([
          contains('Config request body'),
          contains('Config request failed while sending the POST request'),
          contains('credentials from Info.plist'),
        ]),
      );
      expect(calls.map((call) => call.method), [
        'requestTrackingAuthorization',
        'initializeFacebook',
        'presentWebPage',
        'dismissPlatformWebPage',
      ]);
      expect(
        calls.firstWhere((c) => c.method == 'presentWebPage').arguments['url'],
        'https://web.example/test.html',
      );
      expect(logs.join(), isNot(contains('local-test-token')));
    },
  );

  test(
    'logs config parameters, wire bodies and redacted decoded fields',
    () async {
      final config = jsonEncode({
        'platform_token': 'secret-value',
        'player_info_1': 'Test',
      });
      final encrypted = AesCbc.encrypt(
        'ios-platform-api-v2',
        jsonEncode(config),
      );
      final body = jsonEncode({'data': 'v2:$encrypted'});
      await launch(body);
      final request = requests.single;
      final payload = jsonDecode(request.body)['payload'] as String;
      final params = AesCbc.decrypt(
        'ios-platform-api-v2',
        payload.substring(3),
      );
      expect(jsonDecode(params)['timezone'], 'UTC+05:30');
      expect(
        logs,
        contains('[platform] POST ${request.url} parameters $params'),
      );
      expect(logs, contains('[platform] Config request body ${request.body}'));
      expect(logs, contains('[platform] Config HTTP 200 response body $body'));
      final decoded = logs.singleWhere(
        (line) => line.contains('Decrypted config response body'),
      );
      expect(decoded, contains('"platform_token":"[REDACTED]"'));
      expect(decoded, contains('"player_info_1":"Test"'));
      expect(logs.last, contains('Skipping Facebook SDK initialization'));
      expect(logs.join(), isNot(contains('secret-value')));
    },
  );

  test(
    'sends config over HTTP and distinguishes unsupported schemes',
    () async {
      await launch('Service unavailable', statusCode: 503);
      expect(requests.single.url.path, '/platform/config');
      expect(
        logs,
        contains(
          '[platform] Config HTTP 503 response body Service unavailable',
        ),
      );
      await launch('', bytecode: compile('ftp://127.0.0.1:${server.port}'));
      expect(requests, hasLength(1));
      expect(
        logs,
        contains(
          '[platform] Config request failed before receiving a response. Expected an HTTP or HTTPS URL.',
        ),
      );
    },
  );

  test('reports Facebook credential source and the native call outcome', () async {
    final encrypted = AesCbc.encrypt(
      'ios-platform-api-v2',
      jsonEncode({
        'platform_id': '111111111111',
        'platform_token': 'remote-secret-token',
      }),
    );
    await launch(jsonEncode({'data': 'v2:$encrypted'}));
    expect(
      logs,
      containsAllInOrder([
        '[platform] Initializing the Facebook SDK with credentials from config',
        '[platform] Native Facebook SDK initialization call completed',
      ]),
    );
    expect(logs.join(), isNot(contains('remote-secret-token')));

    logs.clear();
    const local = {
      'FacebookAppID': '222222222222',
      'FacebookClientToken': 'local-secret-token',
    };
    await launch('', statusCode: 503, runner: local);
    expect(
      logs,
      containsAllInOrder([
        '[platform] Initializing the Facebook SDK with credentials from Info.plist',
        '[platform] Facebook SDK initialization failed (native_error)',
      ]),
    );
    expect(logs.join(), isNot(contains('local-secret-token')));
    expect(logs.join(), isNot(contains('call completed')));

    logs.clear();
    await launch('', statusCode: 503, runner: local, enableLog: false);
    final ids = calls
        .where((call) => call.method == 'initializeFacebook')
        .map((call) => call.arguments['appId']);
    expect(ids, ['111111111111', '222222222222', '222222222222']);
    expect(logs, isEmpty);
  });

  test(
    'logging disabled sends the request without printing API data',
    () async {
      await launch('', statusCode: 204, enableLog: false);
      expect(requests, hasLength(1));
      expect(logs, isEmpty);
    },
  );
}
