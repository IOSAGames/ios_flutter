import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' show Ed25519, SimpleKeyPair;
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ios_flutter/main.dart' as app;
import 'package:ios_flutter/src/evc/contract.dart';
import 'package:ios_flutter/src/evc/host_bridge.dart' as bridge;

import 'fixtures/reference_cipher.dart';

import '../tool/build_platform.dart' as build;

class _LoopbackOverrides extends HttpOverrides {}

const _key = 'ios-platform-api-v2';
const _su = 'https://web.example/game';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('published EVC matches C# and independent AES-CBC at block boundaries', () async {
    final bytes = await File('assets/platform.evc').readAsBytes();
    final runtime = Runtime(ByteData.sublistView(bytes));
    var nonce = 0;
    runtime.registerBridgeFunc(bridgeLibrary, 'randomBytes16', (rt, _, __) {
      return rt.wrap(List.filled(16, ++nonce), recursive: true);
    });
    String call(String function, String text) => (runtime.executeLib(
      'package:platform_v2/main.dart',
      function,
      [$String(text)],
    ) as $String).$value;
    const fixture =
        'c_CC4dI_lKaFNNamXU-WdSW0GmLhTpQczwNAwBgoqbsyd1Kqt1p0xEAmfHgtP_P-Q-45KBvsxsARtz3Uh_BMPyK2fK4izUO0x81uJDSo04doA3UpX5ovuH2rKITorFBC';
    expect(jsonDecode(call('_decryptPayload', fixture))['player_info_1'], '中文');
    for (final text in [
      '',
      'a',
      'b' * 15,
      'c' * 16,
      'd' * 17,
      'e' * 32,
      '中文🙂\uFFFD',
    ]) {
      final encrypted = call('_encryptPayload', text);
      expect(AesCbc.decrypt(_key, encrypted), text);
      expect(call('_encryptPayload', text), isNot(encrypted));
      final vector = text.isEmpty ? encrypted : AesCbc.encrypt(_key, text);
      expect(call('_decryptPayload', vector), text);
    }
    final badPadding = base64Url.decode(
      base64Url.normalize(AesCbc.encrypt(_key, 'a')),
    );
    badPadding[15] ^= 15; // Changes the last plaintext padding byte to zero.
    expect(call('_decryptPayload', base64Url.encode(badPadding)), '');
    for (final invalid in ['', 'invalid', '@', 'AAAA===', 'AA']) {
      expect(call('_decryptPayload', invalid), '');
    }
  });

  group('downloaded platform.evc', () {
    late HttpServer server;
    late List<String> calls;
    late List<http.Request> requests;
    late Map<String, String> runner;
    late Map<String, dynamic> config;
    late http.Response Function() reply;
    late Map webPage;
    late Map facebook;
    late String cached;
    late String publisherKey;
    late List<int> module;
    late List<int> published;
    late SimpleKeyPair signer;

    setUpAll(() async {
      signer = await Ed25519().newKeyPair();
      publisherKey = base64Encode((await signer.extractPublicKey()).bytes);
      published = await build.signPlatform(
        await File('assets/platform.evc').readAsBytes(),
        signer,
      );
    });

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      module = published;
      calls = [];
      requests = [];
      cached = '';
      webPage = facebook = {};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        calls.add('download');
        req.response.add(module);
        await req.response.close();
      });
      runner = {
        'PlatformPatchURL': 'http://127.0.0.1:${server.port}/platform.evc',
        'PrivacyUrl': 'local',
        'FacebookAppID': 'ignored',
        'FacebookClientToken': 'ignored',
      };
      config = {
        'platform_id': '123456789012345',
        'platform_token': 'test-client-token',
        'su': _su,
        'player_info_1': '测试',
      };
      reply = () {
        final data = AesCbc.encrypt(_key, jsonEncode(jsonEncode(config)));
        return http.Response(jsonEncode({'data': 'v2:$data'}), 200);
      };
      messenger.setMockMethodCallHandler(bridge.hostChannel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'getRunnerConfiguration':
            return {...runner, 'cachedWebAddress': cached};
          case 'getDeviceInfo':
            return {
              'language': 'zh-CN',
              'region': 'CN',
              'timezone': 'Asia/Shanghai',
            };
          case 'initializeFacebook':
            facebook = call.arguments as Map;
          case 'saveWebAddress':
            cached = call.arguments as String;
          case 'presentWebPage':
            webPage = call.arguments as Map;
        }
        return null;
      });
    });

    tearDown(() async {
      await server.close(force: true);
      messenger.setMockMethodCallHandler(bridge.hostChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    Future<void> launch() => HttpOverrides.runWithHttpOverrides(
      () => http.runWithClient(
        app.PlatformStartup(publisherKey: publisherKey).start,
        () => MockClient((request) async {
          calls.add('config');
          requests.add(request);
          return reply();
        }),
      ),
      _LoopbackOverrides(),
    );

    Future<Object?> post(String name, Map<String, Object> parameters) {
      final response = Completer<Object?>();
      awaitMessage(ByteData? data) =>
          response.complete(const StandardMethodCodec().decodeEnvelope(data!));
      messenger.handlePlatformMessage(
        bridge.hostChannel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('webMessage', {'name': name, 'parameters': parameters}),
        ),
        awaitMessage,
      );
      return response.future;
    }

    test(
      'awaits config, sets Facebook credentials, then presents TestUserID',
      () async {
        runner['TestUserID'] = ' https://test.example/preview ';
        runner['FacebookAppID'] = '987654321098765';
        runner['FacebookClientToken'] = 'local-client-token';
        await launch();
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'getDeviceInfo',
          'config',
          'initializeFacebook',
          'presentWebPage',
        ]);
        final request = requests.single;
        expect(request.method, 'POST');
        expect(request.url.toString(), 'https://99.83.141.176/platform/config');
        final payload = jsonDecode(request.body)['payload'] as String;
        expect(payload, startsWith('v2:'));
        expect(jsonDecode(AesCbc.decrypt(_key, payload.substring(3))), {
          'channel': '146',
          'language': 'zh-CN',
          'region': 'CN',
          'timezone': 'Asia/Shanghai',
        });
        expect(facebook, {
          'appId': config['platform_id'],
          'clientToken': config['platform_token'],
        });
        expect(webPage['url'], 'https://test.example/preview');
        expect(webPage['settings']['fullScreen'], true);
        expect(webPage['script'], contains('window.iosapp.postMessage'));
        expect(await post('AddToCart', {'value': 2.5, 'currency': 'CNY'}), {
          'command': 'logEvent',
          'name': 'fb_mobile_add_to_cart',
          'value': 2.5,
          'currency': 'CNY',
        });
        expect(await post('openWindow', {'url': _su}), {
          'command': 'openURL',
          'url': _su,
        });
        expect(
          (await post('Purchased', {'value': 3, 'currency': 'USD'})
              as Map)['command'],
          'logPurchase',
        );
      },
    );

    test('replacing only the downloaded EVC switches API, cipher key and message mapping', () async {
      const nextKey = 'interop-test-api-key';
      String keyBytes(String secret) =>
          base64Encode(sha256.convert(utf8.encode(secret)).bytes);
      final sources = build.readPlatformSources();
      sources['main.dart'] = sources['main.dart']!
          .replaceFirst('/platform/config', '/alternate/config')
          .replaceFirst(
            'url, _webViewSettings, _postMessageScript',
            "url, {'options': _userConfig}, _postMessageScript",
          );
      sources['cipher.dart'] = sources['cipher.dart']!.replaceFirst(
        keyBytes(_key),
        keyBytes(nextKey),
      );
      sources['post_message.dart'] = sources['post_message.dart']!.replaceFirst(
        'fb_mobile_add_to_cart',
        'updated_cart',
      );
      module = await build.signPlatform(build.compilePlatform(sources), signer);
      reply = () {
        final data = AesCbc.encrypt(nextKey, jsonEncode(config));
        return http.Response(jsonEncode({'data': 'v2:$data'}), 200);
      };
      await launch();
      final request = requests.single;
      expect(request.url.path, '/alternate/config');
      final payload = jsonDecode(request.body)['payload'] as String;
      expect(
        jsonDecode(AesCbc.decrypt(nextKey, payload.substring(3)))['channel'],
        '146',
      );
      expect(webPage['url'], _su);
      expect(webPage['settings']['options'], {
        'privacyurl': 'local',
        'player_info_1': '测试',
      });
      expect(
        (await post('AddToCart', {'value': '2.50'}) as Map)['name'],
        'updated_cart',
      );
      expect(await post('AddToCart', {'value': 'Infinity'}), isEmpty);
      expect(await post('Purchased', {'value': 2}), isEmpty);
    });

    test(
      'saves a valid su and reuses it on the next launch with invalid su',
      () async {
        runner['TestUserID'] = 'not a URL';
        config['platform_id'] = 'invalid-id';
        await launch();
        expect(cached, _su);
        expect(webPage['url'], _su);
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'getDeviceInfo',
          'config',
          'saveWebAddress',
          'presentWebPage',
        ]);
        calls.clear();
        config['su'] = 'javascript:void(0)';
        config['platform_id'] = '123456789012345';
        config['platform_token'] = ' ';
        await launch();
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'getDeviceInfo',
          'config',
          'presentWebPage',
        ]);
        expect(webPage['url'], _su);
        expect(cached, _su);
      },
    );

    test(
      'either invalid remote credential falls back to the complete plist pair',
      () async {
        runner['FacebookAppID'] = '987654321098765';
        runner['FacebookClientToken'] = 'local-client-token';
        for (final credentials in [
          {'platform_id': 'invalid', 'platform_token': 'remote-client-token'},
          {'platform_id': '123456789012345', 'platform_token': ' '},
        ]) {
          calls.clear();
          config.addAll(credentials);
          await launch();
          expect(facebook, {
            'appId': '987654321098765',
            'clientToken': 'local-client-token',
          });
          expect(
            calls.where((method) => method == 'initializeFacebook'),
            hasLength(1),
          );
          expect(
            calls.indexOf('config'),
            lessThan(calls.indexOf('initializeFacebook')),
          );
          expect(
            calls.indexOf('initializeFacebook'),
            lessThan(calls.indexOf('presentWebPage')),
          );
        }
      },
    );

    test(
      'bad HTTP, ciphertext and JSON use plist credentials and the cached URL',
      () async {
        runner['FacebookAppID'] = '987654321098765';
        runner['FacebookClientToken'] = 'local-client-token';
        cached = _su;
        for (final response in [
          http.Response('', 503),
          http.Response('broken', 200),
          http.Response('{"data":"v2:invalid"}', 200),
          http.Response(
            jsonEncode({'data': 'v2:${AesCbc.encrypt(_key, 'invalid json')}'}),
            200,
          ),
        ]) {
          calls.clear();
          webPage = {};
          reply = () => response;
          await launch();
          expect(webPage['url'], _su);
          expect(facebook, {
            'appId': '987654321098765',
            'clientToken': 'local-client-token',
          });
          expect(calls, [
            'getRunnerConfiguration',
            'download',
            'getDeviceInfo',
            'config',
            'initializeFacebook',
            'presentWebPage',
          ]);
        }
      },
    );

    test(
      'an overflowing port in TestUserID falls back to the remote URL',
      () async {
        runner['TestUserID'] =
            'https://example.test:999999999999999999999999999';
        await launch();
        expect(webPage['url'], _su);
      },
    );

    test(
      'invalid test, remote and stored URLs leave the home page blank',
      () async {
        config = {'su': 'https://example.test:99999/path'};
        runner['TestUserID'] = 'https://bad host';
        cached = 'file:///private/data';
        await launch();
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'getDeviceInfo',
          'config',
        ]);
      },
    );
  });
}
