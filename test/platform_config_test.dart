import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' show Ed25519, SimpleKeyPair;
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ios_flutter/services/music_service.dart';
import 'package:ios_flutter/services/platform_manager.dart' as app;
import 'package:ios_flutter/src/host_channel.dart' as bridge;
import 'package:ios_flutter/src/patch_signature.dart';

import 'fixtures/reference_cipher.dart';

import '../tool/build_platform.dart' as build;
import '../tool/sync_ios_config.dart' show updatePlatformSource;

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (uri) => 'PROXY 127.0.0.1:$port';
}

typedef _Reply = ({int status, String body});

const _key = 'ios-platform-api-v2';
const _su = 'https://web.example/game';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('EVC cipher matches C# and independent AES-CBC at block boundaries', () {
    final sources = build.readPlatformSources();
    sources['main.dart'] = """${sources['main.dart']}
String encrypt(String text) => _encryptPayload(text);
String decrypt(String text) => _decryptPayload(text);
""";
    final bytes = Uint8List.fromList(build.compilePlatform(sources));
    final runtime = Runtime(bytes.buffer);
    String call(String name, String text) => runtime.executeLib(
      'package:platform_v2/main.dart',
      name,
      arguments: {'text': text},
    ) as String;

    const fixture =
        'c_CC4dI_lKaFNNamXU-WdSW0GmLhTpQczwNAwBgoqbsyd1Kqt1p0xEAmfHgtP_P-Q-45KBvsxsARtz3Uh_BMPyK2fK4izUO0x81uJDSo04doA3UpX5ovuH2rKITorFBC';
    expect(call('decrypt', fixture), AesCbc.decrypt(_key, fixture));
    final standard = base64.encode(
      base64Url.decode(base64Url.normalize(fixture)),
    );
    expect(call('decrypt', standard), call('decrypt', fixture));
    expect(
      call('decrypt', '${standard.substring(0, 5)} ${standard.substring(5)}'),
      '',
    );
    for (final text in [
      '',
      'a',
      'b' * 15,
      'c' * 16,
      'd' * 17,
      'e' * 32,
      'Test🙂\uFFFD',
    ]) {
      final encrypted = call('encrypt', text);
      expect(AesCbc.decrypt(_key, encrypted), text);
      expect(call('encrypt', text), isNot(encrypted));
      final vector = text.isEmpty ? encrypted : AesCbc.encrypt(_key, text);
      expect(call('decrypt', vector), text);
    }
    final badPadding = base64Url.decode(
      base64Url.normalize(AesCbc.encrypt(_key, 'a')),
    );
    badPadding[15] ^= 15; // Changes the last plaintext padding byte to zero.
    expect(call('decrypt', base64Url.encode(badPadding)), '');
    for (final invalid in ['', 'invalid', '@', 'AAAA===', 'AA']) {
      expect(call('decrypt', invalid), '');
    }
  });

  group('downloaded platform.evc', () {
    late HttpServer server;
    late List<String> calls;
    late List<({String method, Uri url, String body})> requests;
    late Map<String, String> runner;
    late Map<String, dynamic> config;
    late _Reply Function() reply;
    late Map webPage;
    Future<int> Function()? authorize;
    bool failPresentation = false;
    late Map facebook;
    late File cached;
    late List<int> module;
    late List<int> published;

    late SimpleKeyPair signer;
    late String publisherKey;
    Map<String, String> testSources() {
      final sources = build.readPlatformSources();
      sources['main.dart'] = updatePlatformSource(
        sources['main.dart']!,
        appAddress: 'http://platform.example.test/api',
        appChannel: '146',
      );
      return sources;
    }

    setUpAll(() async {
      signer = await Ed25519().newKeyPair();
      publisherKey = base64Encode((await signer.extractPublicKey()).bytes);
      published = await build.signPlatform(
        build.compilePlatform(testSources()),
        signer,
      );
    });

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      module = published;
      calls = [];
      authorize = null;
      failPresentation = false;
      requests = [];
      final dataDirectory = await Directory.systemTemp.createTemp(
        'platform-data-',
      );
      addTearDown(() => dataDirectory.delete(recursive: true));
      cached = File.fromUri(dataDirectory.uri.resolve('lastWebAddress'));
      webPage = facebook = {};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.method == 'POST') {
          calls.add('config');
          requests.add((
            method: req.method,
            url: req.requestedUri,
            body: await utf8.decoder.bind(req).join(),
          ));
          final response = reply();
          req.response.statusCode = response.status;
          req.response.add(utf8.encode(response.body));
        } else {
          calls.add('download');
          req.response.add(module);
        }
        await req.response.close();
      });
      runner = {
        'moduleDataDirectory': dataDirectory.path,
        'language': 'zh-CN',
        'region': 'CN',
        'timezone': 'Asia/Shanghai',
        'PlatformPatchURL': 'http://127.0.0.1:${server.port}/platform.evc',
        'PrivacyUrl': 'local',
        'FacebookAppID': 'ignored',
        'FacebookClientToken': 'ignored',
      };
      config = {
        'platform_id': '123456789012345',
        'platform_token': 'test-client-token',
        'su': _su,
        'player_info_1': 'Test',
      };
      reply = () {
        final data = AesCbc.encrypt(_key, jsonEncode(jsonEncode(config)));
        return (body: jsonEncode({'data': 'v2:$data'}), status: 200);
      };
      messenger.setMockMethodCallHandler(bridge.hostChannel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'getRunnerConfiguration':
            return runner;
          case 'requestTrackingAuthorization':
            return authorize == null ? 2 : await authorize!();
          case 'initializeFacebook':
            facebook = call.arguments as Map;
          case 'presentWebPage':
            webPage = call.arguments as Map;
            if (failPresentation) {
              throw PlatformException(code: 'host_unavailable');
            }
        }
        return null;
      });
    });

    tearDown(() async {
      await server.close(force: true);
      messenger.setMockMethodCallHandler(bridge.hostChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    Future<app.PlatformResult> launch({String? key}) {
      final startup = app.PlatformManager(publisherKey: key ?? publisherKey);
      addTearDown(startup.dispose);
      return HttpOverrides.runWithHttpOverrides(
        startup.initialize,
        _LoopbackOverrides(server.port),
      );
    }

    Future<Object?> sendMessage(MethodCall call) {
      final response = Completer<Object?>();
      awaitMessage(ByteData? data) =>
          response.complete(const StandardMethodCodec().decodeEnvelope(data!));
      messenger.handlePlatformMessage(
        bridge.hostChannel.name,
        const StandardMethodCodec().encodeMethodCall(call),
        awaitMessage,
      );
      return response.future;
    }

    Future<Object?> post(String name, Map<String, Object> parameters) =>
        sendMessage(
          MethodCall('webMessage', {'name': name, 'parameters': parameters}),
        );

    test(
      'Runner loads the empty and renamed hot EVC at the same URL',
      () async {
        // CI uses a disposable key. Release verification uses the actual local
        // artifacts and the public key embedded in Runner, without publishing.
        const release = bool.fromEnvironment('VERIFY_PLATFORM_ARTIFACTS');
        final key = release ? platformPublisherKey : publisherKey;
        final tmp = await Directory.systemTemp.createTemp('evc-rename-');
        addTearDown(() => tmp.delete(recursive: true));
        final url = runner['PlatformPatchURL'];
        for (final target in build.PlatformTarget.values) {
          final file = File.fromUri(tmp.uri.resolve(target.filename));
          final raw = release
              ? await File('build/platform/${target.filename}').readAsBytes()
              : build.compilePlatform(
                  build.readPlatformSources(Directory(target.directory)),
                );
          if (release) {
            await File('build/remote_patch/${target.filename}').copy(file.path);
          } else {
            await file.writeAsBytes(await build.signPlatform(raw, signer));
          }
          final deployed = target == build.PlatformTarget.app
              ? file
              : await file.rename(
                  File.fromUri(tmp.uri.resolve('platform.evc')).path,
                );
          final bytes = await deployed.readAsBytes();
          expect(await verifySignedPatch(bytes, key), raw);
          module = bytes;
          calls.clear();
          expect(runner['PlatformPatchURL'], url);
          expect(await launch(key: key), app.PlatformResult.success);
          if (target == build.PlatformTarget.app) {
            expect(calls, ['getRunnerConfiguration', 'download']);
            expect(requests, isEmpty);
            expect(MusicService.instance.pausedByPlatform, isFalse);
          } else {
            expect(calls, [
              'getRunnerConfiguration',
              'download',
              'requestTrackingAuthorization',
              'config',
              'initializeFacebook',
              'presentWebPage',
            ]);
            expect(webPage['url'], _su);
            expect(
              await post('addToCart', {'value': 1}),
              containsPair('command', 'logEvent'),
            );
          }
        }
      },
    );

    test('only closing the current page releases its pause', () async {
      authorize = () async => 3;
      expect(await launch(), app.PlatformResult.success);
      final music = MusicService.instance;
      music.setPlaybackRequested(true);
      addTearDown(() => music.setPlaybackRequested(false));
      expect(music.shouldPlay.value, isFalse);
      await sendMessage(const MethodCall('platformWebPageClosed', 'other'));
      expect(music.shouldPlay.value, isFalse);
      await sendMessage(
        MethodCall('platformWebPageClosed', webPage['session']),
      );
      expect(music.shouldPlay.value, isTrue);
    });

    test(
      'the updated EVC runs with the original three host capabilities',
      () async {
        final sources = testSources();
        sources['main.dart'] = sources['main.dart']!.replaceFirst(
          'Future<void> initialization(',
          """
Future<void> initialization(Map host, Map<String, String> configuration) async {
  await legacyStart({
    'initializeFacebook': host['initializeFacebook'],
    'registerPostMessage': host['registerPostMessage'],
    'presentWebPage': host['presentWebPage'],
  }, configuration);
}
Future<void> legacyStart(""",
        );
        module = await build.signPlatform(
          build.compilePlatform(sources),
          signer,
        );
        expect(await launch(), app.PlatformResult.success);
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'config',
          'initializeFacebook',
          'presentWebPage',
        ]);
        expect(MusicService.instance.pausedByPlatform, isFalse);
      },
    );

    test(
      'waits for ATT before sending any config request, even on denial',
      () async {
        final started = Completer<void>();
        final answer = Completer<int>();
        authorize = () {
          started.complete();
          return answer.future;
        };
        final launching = launch();
        await started.future.timeout(const Duration(seconds: 5));
        expect(requests, isEmpty);
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'requestTrackingAuthorization',
        ]);
        answer.complete(2);
        expect(await launching, app.PlatformResult.success);
        expect(requests, hasLength(1));
        expect(MusicService.instance.pausedByPlatform, isTrue);
        expect(calls.last, 'presentWebPage');
      },
    );

    test(
      'ATT channel errors still allow config and Facebook initialization',
      () async {
        authorize = () async => throw PlatformException(code: 'failed');
        expect(await launch(), app.PlatformResult.success);
        expect(
          calls,
          containsAllInOrder([
            'requestTrackingAuthorization',
            'config',
            'initializeFacebook',
            'presentWebPage',
          ]),
        );
      },
    );

    test('presentation errors release the module music pause', () async {
      failPresentation = true;
      expect(await launch(), app.PlatformResult.initFailed);
      expect(MusicService.instance.pausedByPlatform, isFalse);
    });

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
          'requestTrackingAuthorization',
          'config',
          'initializeFacebook',
          'presentWebPage',
        ]);
        final request = requests.single;
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'http://platform.example.test/api/platform/config',
        );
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
      final sources = testSources();
      sources['main.dart'] = sources['main.dart']!
          .replaceFirst('/platform/config', '/alternate/config')
          .replaceFirst(
            'url, _webViewSettings, _postMessageScript',
            "url, {..._webViewSettings, 'options': _userConfig}, _postMessageScript",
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
        return (body: jsonEncode({'data': 'v2:$data'}), status: 200);
      };
      await launch();
      final request = requests.single;
      expect(request.url.path, '/api/alternate/config');
      final payload = jsonDecode(request.body)['payload'] as String;
      expect(
        jsonDecode(AesCbc.decrypt(nextKey, payload.substring(3)))['channel'],
        '146',
      );
      expect(webPage['url'], _su);
      expect(webPage['settings']['options'], {
        'privacyurl': 'local',
        'player_info_1': 'Test',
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
        expect(await cached.readAsString(), _su);
        expect(webPage['url'], _su);
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'requestTrackingAuthorization',
          'config',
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
          'requestTrackingAuthorization',
          'config',
          'presentWebPage',
        ]);
        expect(webPage['url'], _su);
        expect(await cached.readAsString(), _su);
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
      'bad responses use plist credentials and the previous UserDefaults cache',
      () async {
        runner['FacebookAppID'] = '987654321098765';
        runner['FacebookClientToken'] = 'local-client-token';
        runner['platform.lastWebAddress'] = _su;
        for (final response in [
          (body: '', status: 503),
          (body: 'broken', status: 200),
          (body: '{"data":"v2:invalid"}', status: 200),
          (
            body: jsonEncode({
              'data': 'v2:${AesCbc.encrypt(_key, 'invalid json')}',
            }),
            status: 200,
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
            'requestTrackingAuthorization',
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
        await cached.writeAsString('file:///private/data');
        await launch();
        expect(calls, [
          'getRunnerConfiguration',
          'download',
          'requestTrackingAuthorization',
          'config',
        ]);
      },
    );
  });
}
