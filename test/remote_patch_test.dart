import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ios_flutter/main.dart' as app;
import 'package:ios_flutter/src/evc/runtime.dart';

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

  late List<int> probe;
  const present =
      "await host['presentWebPage'](configuration['TestUserID'], {}, '');";

  setUpAll(() async {
    probe = build.compilePlatform({
      'main.dart':
          'Future<void> initialization(Map host, Map configuration) async { $present }',
    });
    signer = await Ed25519().newKeyPair();
    publisherKey = base64Encode((await signer.extractPublicKey()).bytes);
  });

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    calls = [];
    requests = 0;
    patchUrl = 'http://127.0.0.1:${server.port}/module.evc';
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
        await Future.wait([startup.start(), startup.start()]);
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
              'http://127.0.0.1:8080/platform.evc?token=private',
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
    await File.fromUri(root.uri.resolve('main.dart')).writeAsString("""
import 'logic/page.dart';
Future<void> initialization(Map host, Map configuration) async {
  await presentPage(host, configuration);
}
""");
    await File.fromUri(root.uri.resolve('logic/page.dart')).writeAsString("""
Future<void> presentPage(Map host, Map configuration) async { $present }
""");
    final bytes = build.compilePlatform(build.readPlatformSources(root));
    final first = PlatformModule.load(bytes, {
      'TestUserID': 'https://one.test',
    });
    final second = PlatformModule.load(bytes, {
      'TestUserID': 'https://two.test',
    });
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    expect(calls, isEmpty);

    final initialized = first.initialization();
    expect(identical(initialized, first.initialization()), isTrue);
    await initialized;
    await second.initialization();
    expect(calls.map((c) => c.method), ['presentWebPage', 'presentWebPage']);
    expect(calls.map((c) => c.arguments['url']), [
      'https://one.test',
      'https://two.test',
    ]);
  });

  test(
    'missing module entry retries loading without starting business code',
    () async {
      final patch = await build.signPlatform(
        build.compilePlatform({'main.dart': 'void other() {}'}),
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
        build.compilePlatform({
          'main.dart': """
void initialization(Map host, Map configuration) {
  host['presentWebPage']('https://once.test', {}, '');
  throw StateError('failed synchronously');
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
        'presentWebPage',
      ]);
    },
  );

  test(
    'a failed initialization Future runs once and releases its host',
    () async {
      final patch = await build.signPlatform(
        build.compilePlatform({
          'main.dart':
              """
Future<void> initialization(Map host, Map configuration) async {
  $present
  throw StateError('entry failed');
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
        'presentWebPage',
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
      patchUrl = 'https://127.0.0.1:${tlsServer.port}/platform.evc';
    });
    tearDown(() => tlsServer.close(force: true));

    for (final signed in [false, true]) {
      test(
        signed
            ? 'loads an existing signed file'
            : 'loads raw EVC module using only the URL',
        () async {
          final raw = probe;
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
          Uri.parse('http://127.0.0.1:${server.port}/platform.evc'),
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

  test('two failures then verified remote EVC module initializes on the third attempt', () async {
    final patch = await build.signPlatform(probe, signer);
    server.listen((req) async {
      requests++;
      expect(req.uri.path, '/module.evc');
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
      'presentWebPage',
    ]);
    expect(calls.last.arguments['url'], 'https://test.example/');
  });

  test('three failures leave the host idle', () async {
    server.listen((req) async {
      requests++;
      req.response.statusCode = 404;
      await req.response.close();
    });
    await start();
    expect(requests, 3);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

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

  test('unsigned EVC over HTTP never runs', () async {
    final raw = probe;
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
    patchUrl = 'http://192.168.0.102:8080/platform.evc';
    final module = probe;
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
      'presentWebPage',
    ]);
  });
}
