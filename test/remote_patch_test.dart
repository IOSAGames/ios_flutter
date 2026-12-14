import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ios_flutter/services/platform_manager.dart' as app;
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
  _UnavailableNetwork([
    this.failure = const SocketException(
      'Connection failed',
      osError: OSError('No route to host', 65),
    ),
  ]);

  final Exception failure;
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw failure;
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
  late bool enableLog;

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
    enableLog = false;
    patchUrl = 'http://127.0.0.1:${server.port}/module.evc';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getRunnerConfiguration') {
        return {
          'PlatformPatchURL': patchUrl,
          'EnableDebugLog': enableLog.toString(),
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

  Future<app.PlatformResult> start([HttpOverrides? overrides]) =>
      HttpOverrides.runWithHttpOverrides(() async {
        final startup = app.PlatformManager(publisherKey: publisherKey);
        addTearDown(startup.dispose);
        final result = startup.initialize();
        expect(identical(startup.initialize(), result), isTrue);
        await result;
        expect(identical(startup.initialize(), result), isTrue);
        return result;
      }, overrides ?? _LoopbackOverrides(server.port));

  List<String> captureLogs({bool enabled = true}) {
    enableLog = enabled;
    final messages = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
    addTearDown(() => debugPrint = original);
    return messages;
  }

  test(
    'socket failures log the destination and OS error on each attempt',
    () async {
      final logs = captureLogs();
      patchUrl = 'http://127.0.0.1:8080/platform.evc?token=private';

      await start(_UnavailableNetwork());

      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
      expect(logs, everyElement(matches(r'^\[platform\] \[host \+\d+ms\] ')));
      expect(
        logs.where((line) => line.contains('Retrying in 1000ms')),
        hasLength(2),
      );
      expect(logs.last, contains('Platform result=downloadFailed'));
      expect(logs.join(), isNot(contains('private')));
      final messages = logs
          .where((line) => line.contains('download failed'))
          .toList();
      expect(messages, hasLength(3));
      for (var i = 0; i < messages.length; i++) {
        expect(messages[i], contains('download failed (${i + 1}/3)'));
        expect(messages[i], contains('http://127.0.0.1:8080'));
        expect(messages[i], contains('No route to host'));
        expect(messages[i], contains('65'));
      }
    },
  );

  for (final failure in [
    const SocketException(
      'Local network unavailable',
      osError: OSError('No route', 65),
    ),
    TimeoutException('Patch download timed out'),
  ]) {
    test('three ${failure.runtimeType}s are final', () async {
      final network = _UnavailableNetwork(failure);
      expect(await start(network), app.PlatformResult.downloadFailed);
      expect(network.attempts, 3);
      expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
    });
  }

  test('a patch signed with the wrong key is rejected immediately', () async {
    final logs = captureLogs();
    final patch = await build.signPlatform(probe, await Ed25519().newKeyPair());
    server.listen((req) async {
      requests++;
      req.response.add(patch);
      await req.response.close();
    });
    expect(await start(), app.PlatformResult.loadFailed);
    expect(
      logs,
      containsAllInOrder([
        contains('Verifying Ed25519'),
        contains('Signature verification failed'),
        contains('Platform result=loadFailed'),
      ]),
    );
    expect(requests, 1);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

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

  test('missing module entry ends loading without retry', () async {
    final patch = await build.signPlatform(
      build.compilePlatform({'main.dart': 'void other() {}'}),
      signer,
    );
    server.listen((req) async {
      requests++;
      req.response.add(patch);
      await req.response.close();
    });
    expect(await start(), app.PlatformResult.loadFailed);
    expect(requests, 1);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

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
      expect(await start(), app.PlatformResult.initFailed);
      expect(requests, 1);
      expect(calls.map((c) => c.method), [
        'getRunnerConfiguration',
        'presentWebPage',
        'dismissPlatformWebPage',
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
      expect(await start(), app.PlatformResult.initFailed);
      expect(requests, 1);
      expect(calls.map((call) => call.method), [
        'getRunnerConfiguration',
        'presentWebPage',
        'dismissPlatformWebPage',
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
    final logs = captureLogs();
    final patch = await build.signPlatform(probe, signer);
    server.listen((req) async {
      requests++;
      expect(req.uri.path, '/module.evc');
      if (requests < 3) {
        req.response.statusCode = 503;
      } else {
        req.response.add(patch);
      }
      await req.response.close();
    });
    await start();
    expect(
      logs,
      containsAllInOrder([
        contains('Received Runner configuration'),
        contains('HTTP 503'),
        contains('Retrying in 1000ms'),
        contains('HTTP 503'),
        contains('Retrying in 1000ms'),
        contains('HTTP 200'),
        contains('Received ${patch.length} bytes (3/3)'),
        contains('Signature verified'),
        contains('Reading EVC program'),
        contains('Initializing EVC runtime'),
        contains('Starting initialization'),
        contains('Platform result=success'),
      ]),
    );
    expect(logs.join(), isNot(contains('test.example')));
    expect(requests, 3);
    expect(calls.map((c) => c.method), [
      'getRunnerConfiguration',
      'presentWebPage',
    ]);
    expect(calls.last.arguments['url'], 'https://test.example/');
  });

  test('three HTTP failures return downloadFailed', () async {
    server.listen((req) async {
      requests++;
      req.response.statusCode = 404;
      await req.response.close();
    });
    expect(await start(), app.PlatformResult.downloadFailed);
    expect(requests, 3);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

  test('legacy EVC bytes fail without a second download', () async {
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
    expect(await start(), app.PlatformResult.loadFailed);
    expect(requests, 1);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

  test('unsigned EVC over HTTP never runs', () async {
    final logs = captureLogs(enabled: false);
    final raw = probe;
    server.listen((req) async {
      requests++;
      req.response.add(raw);
      await req.response.close();
    });
    expect(await start(), app.PlatformResult.loadFailed);
    expect(logs, isEmpty);
    expect(requests, 1);
    expect(calls.map((c) => c.method), ['getRunnerConfiguration']);
  });

  test(
    'LAN HTTP rejects tampered payloads and other signers on separate launches',
    () async {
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
      for (final outcome in [
        app.PlatformResult.loadFailed,
        app.PlatformResult.loadFailed,
        app.PlatformResult.success,
      ]) {
        calls.clear();
        expect(await start(), outcome);
        expect(calls.map((c) => c.method), [
          'getRunnerConfiguration',
          if (outcome == app.PlatformResult.success) 'presentWebPage',
        ]);
      }
      expect(requests, 3);
    },
  );
}
