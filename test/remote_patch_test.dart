import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:ios_flutter/main.dart' as app;
import 'package:ios_flutter/src/quickjs/runtime.dart';

import '../tool/build_platform.dart' as build;

class _LoopbackOverrides extends HttpOverrides {
  _LoopbackOverrides(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (_) => 'PROXY 127.0.0.1:$port';
}

class _LocalTlsOverrides extends HttpOverrides {
  _LocalTlsOverrides(this.trust);
  final SecurityContext trust;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(trust)..findProxy = (_) => 'DIRECT';
}

class _UnavailableNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException(
      'Connection failed',
      osError: OSError('No route to host', 65),
    );
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('ios_flutter/host');
  late HttpServer server;
  late List<MethodCall> calls;
  late SimpleKeyPair signer;
  late String publisherKey;
  late String patchUrl;
  late int requests;

  setUpAll(() async {
    signer = await Ed25519().newKeyPair();
    publisherKey = base64Encode((await signer.extractPublicKey()).bytes);
  });

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    calls = [];
    requests = 0;
    patchUrl = 'http://127.0.0.1:${server.port}/module.qjs';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getRunnerConfiguration') {
        return {
          'PlatformPatchURL': patchUrl,
          'TestUserID': 'https://test.example/',
        };
      }
      return null;
    });
  });
  tearDown(() async {
    await server.close(force: true);
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> start([HttpOverrides? overrides]) =>
      HttpOverrides.runWithHttpOverrides(() async {
        final startup = app.PlatformStartup(publisherKey: publisherKey);
        addTearDown(startup.dispose);
        await http.runWithClient(
          () => Future.wait([startup.start(), startup.start()]),
          () => MockClient((_) async => http.Response('', 503)),
        );
        await startup.start();
      }, overrides ?? _LoopbackOverrides(server.port));

  test(
    'socket failures log the destination and OS error on each attempt',
    () async {
      final messages = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
      addTearDown(() => debugPrint = original);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {
          'PlatformPatchURL':
              'http://127.0.0.1:8080/platform.qjs?token=private',
          'EnableDebugLog': 'true',
        };
      });

      await start(_UnavailableNetwork());

      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
      expect(messages, hasLength(3));
      for (var i = 0; i < messages.length; i++) {
        expect(messages[i], contains('下载失败（${i + 1}/3）'));
        expect(messages[i], contains('http://127.0.0.1:8080'));
        expect(messages[i], contains('No route to host'));
        expect(messages[i], contains('65'));
        expect(messages[i], isNot(contains('private')));
      }
    },
  );

  test('independently built modules link without executing and each keep their own host configuration', () async {
    final root = await Directory.systemTemp.createTemp('platform-module-');
    addTearDown(() => root.delete(recursive: true));
    await Directory.fromUri(root.uri.resolve('logic/')).create();
    await File.fromUri(root.uri.resolve('main.js')).writeAsString("""
import { remember } from './logic/address.js';
export async function initialization(host) { await remember(host); }
""");
    await File.fromUri(root.uri.resolve('logic/address.js')).writeAsString("""
export async function remember(host) {
  await host.saveWebAddress(host.startupValues().TestUserID);
}
""");
    final bytes = build.bundlePlatform(build.readPlatformSources(root));
    final first = await PlatformModule.load(bytes, {
      'TestUserID': 'https://one.test',
    });
    final second = await PlatformModule.load(bytes, {
      'TestUserID': 'https://two.test',
    });
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    expect(calls, isEmpty);

    final initialized = first.initialization();
    expect(identical(initialized, first.initialization()), isTrue);
    await initialized;
    await second.initialization();
    expect(calls.map((c) => c.method), ['saveWebAddress', 'saveWebAddress']);
    expect(calls.map((c) => c.arguments), [
      'https://one.test',
      'https://two.test',
    ]);
  });

  test(
    'missing module entry retries loading without starting business code',
    () async {
      final patch = await build.signPlatform(
        build.bundlePlatform({'main.js': 'export function other() {}'}),
        signer,
      );
      server.listen((req) async {
        requests++;
        req.response.add(patch);
        await req.response.close();
      });
      await start();
      expect(requests, 3);
      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
    },
  );

  test(
    'an entry that fails synchronously after a host call runs only once',
    () async {
      final patch = await build.signPlatform(
        build.bundlePlatform({
          'main.js': """
export function initialization(host) {
  host.saveWebAddress('https://once.test');
  throw new Error('failed before returning a Promise');
}
""",
        }),
        signer,
      );
      server.listen((req) async {
        requests++;
        req.response.add(patch);
        await req.response.close();
      });
      await start();
      expect(requests, 1);
      expect(calls.map((c) => c.method), [
        'getRunnerConfiguration',
        'saveWebAddress',
      ]);
    },
  );

  test(
    'a rejected initialization Promise runs once and releases its host',
    () async {
      final patch = await build.signPlatform(
        build.bundlePlatform({
          'main.js': """
export async function initialization(host) {
  await host.saveWebAddress('https://async.test');
  throw new Error('entry failed');
}
""",
        }),
        signer,
      );
      server.listen((req) async {
        requests++;
        req.response.add(patch);
        await req.response.close();
      });
      await start();
      expect(requests, 1);
      expect(calls.map((call) => call.method), [
        'getRunnerConfiguration',
        'saveWebAddress',
      ]);
    },
  );

  group('HTTPS patch download', () {
    const cert = 'test/fixtures/patch_tls/loopback-cert.pem';
    late HttpServer tlsServer;
    late HttpOverrides overrides;
    setUp(() async {
      final serverContext = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey('test/fixtures/patch_tls/loopback-key.pem');
      tlsServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext,
      );
      overrides = _LocalTlsOverrides(
        SecurityContext()..setTrustedCertificates(cert),
      );
      patchUrl = 'https://127.0.0.1:${tlsServer.port}/platform.qjs';
    });
    tearDown(() => tlsServer.close(force: true));

    for (final signed in [false, true]) {
      test(
        signed
            ? 'loads an existing signed file'
            : 'loads raw QuickJS bundle using only the URL',
        () async {
          final raw = await File('assets/platform.qjs').readAsBytes();
          final file = signed ? await build.signPlatform(raw, signer) : raw;
          tlsServer.listen((req) async {
            requests++;
            req.response.add(file);
            await req.response.close();
          });
          await start(overrides);
          expect(requests, 1);
          expect(calls.map((c) => c.method), [
            'getRunnerConfiguration',
            'getDeviceInfo',
            'presentWebPage',
          ]);
        },
      );
    }

    test('a redirect to plain HTTP never starts the module', () async {
      var httpRequests = 0;
      tlsServer.listen((req) async {
        requests++;
        await req.response.redirect(
          Uri.parse('http://127.0.0.1:${server.port}/platform.qjs'),
        );
      });
      server.listen((req) async {
        httpRequests++;
        await req.response.close();
      });
      await start(overrides);
      expect(requests, 3);
      expect(httpRequests, 0);
      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
    });
  });

  test('two failures then verified remote QuickJS bundle initializes on the third attempt', () async {
    final sources = build.readPlatformSources();
    sources['webview_settings.js'] = sources['webview_settings.js']!
        .replaceFirst("'closeButtonTitle': ''", "'closeButtonTitle': 'Remote'");
    final patch = await build.signPlatform(
      build.bundlePlatform(sources),
      signer,
    );
    server.listen((req) async {
      requests++;
      expect(req.uri.path, '/module.qjs');
      if (requests == 1) {
        req.response.statusCode = 503;
      } else {
        req.response.add(requests == 2 ? [1, 2, 3] : patch);
      }
      await req.response.close();
    });
    await start();
    expect(requests, 3);
    expect(calls.map((c) => c.method), [
      'getRunnerConfiguration',
      'getDeviceInfo',
      'presentWebPage',
    ]);
    expect(calls.last.arguments['settings']['closeButtonTitle'], 'Remote');
  });

  test(
    'three failures cancel without running the bundled initializer',
    () async {
      server.listen((req) async {
        requests++;
        req.response.statusCode = 404;
        await req.response.close();
      });
      await start();
      expect(requests, 3);
      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
    },
  );

  test('legacy EVC bytes are retried then cancelled', () async {
    // Prefix of the previous EVC format.
    final malformed = await build.signPlatform([
      69,
      86,
      67,
      0,
      0,
      0,
      0,
      80,
      0,
      0,
      1,
      148,
    ], signer);
    server.listen((req) async {
      requests++;
      req.response.add(malformed);
      await req.response.close();
    });
    await start();
    expect(requests, 3);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

  test('unsigned QuickJS bundle from an older server never runs', () async {
    final raw = await File('assets/platform.qjs').readAsBytes();
    server.listen((req) async {
      requests++;
      req.response.add(raw);
      await req.response.close();
    });
    await start();
    expect(requests, 3);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

  test('LAN HTTP rejects tampered payloads and other signers before accepting a signed update', () async {
    patchUrl = 'http://192.168.0.102:8080/platform.qjs';
    final module = await File('assets/platform.qjs').readAsBytes();
    final patch = await build.signPlatform(module, signer);
    final changed = [...patch];
    changed[0] ^= 1;
    final other = await build.signPlatform(
      module,
      await Ed25519().newKeyPair(),
    );
    final attempts = [changed, other, patch];
    server.listen((req) async {
      requests++;
      req.response.add(attempts[requests - 1]);
      await req.response.close();
    });
    await start();
    expect(requests, 3);
    expect(calls.map((c) => c.method), [
      'getRunnerConfiguration',
      'getDeviceInfo',
      'presentWebPage',
    ]);
  });
}
