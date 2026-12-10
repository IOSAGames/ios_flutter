import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/evc/runtime.dart';
import 'src/patch_signature.dart';

const _hostChannel = MethodChannel('ios_flutter/host');
final _platformStartup = PlatformStartup();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MainApp());
  await WidgetsBinding.instance.endOfFrame;
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    await _hostChannel.invokeMethod<int>('requestTrackingAuthorization');
    await _platformStartup.start();
  }
}

class PlatformStartup {
  PlatformStartup({this.publisherKey = platformPublisherKey});

  final String publisherKey;
  Future<void>? _started;
  PlatformModule? _activeModule;

  Future<void> start() => _started ??= _downloadAndInitialize();

  Future<void> _downloadAndInitialize() async {
    final runner = await _hostChannel.invokeMapMethod<String, String>(
      'getRunnerConfiguration',
    );
    final patchUrl = runner?['PlatformPatchURL']?.trim() ?? '';
    if (runner == null || patchUrl.isEmpty) return;
    final enableLog = runner['EnableDebugLog'] == 'true';
    final module = await _loadModule(patchUrl, runner, enableLog);
    if (module == null) return;
    try {
      if (enableLog) {
        debugPrint('[platform] platform.evc 已加载，开始初始化（EnableDebugLog=YES）');
      }
      await module.initialization();
      if (module.handlesWebMessages) _activeModule = module;
    } catch (error) {
      if (enableLog) debugPrint('平台初始化失败：${error.runtimeType}');
    } finally {
      if (_activeModule == null) await module.dispose();
    }
  }

  Future<void> dispose() async {
    await _started;
    await _activeModule?.dispose();
    _activeModule = null;
  }

  Future<PlatformModule?> _loadModule(
    String patchUrl,
    Map<String, String> runner,
    bool enableLog,
  ) async {
    for (var attempt = 1; attempt <= 3; attempt++) {
      Uri? uri;
      var stage = '下载';
      try {
        uri = Uri.parse(patchUrl);
        final file = await _downloadPatch(uri);
        stage = '加载';
        if (uri.scheme == 'https') {
          try {
            // Trusted HTTPS can serve raw EVC or a signed distribution.
            return PlatformModule.load(file, runner);
          } on FormatException {
            // Signed files contain trailing bytes beyond the EVC payload.
          }
        }
        final payload = await verifySignedPatch(file, publisherKey);
        return PlatformModule.load(payload, runner);
      } on SocketException catch (error) {
        if (enableLog) {
          debugPrint(
            '补丁$stage失败（$attempt/3） ${uri?.origin}：'
            'SocketException: ${error.osError ?? error.message}',
          );
        }
        // iOS can reject the first connection while the local network alert is open.
        if (attempt < 3) await Future<void>.delayed(Duration(seconds: attempt));
      } catch (error) {
        if (enableLog) {
          debugPrint('补丁$stage失败（$attempt/3）：${error.runtimeType}');
        }
      }
    }
    return null;
  }
}

Future<Uint8List> _downloadPatch(Uri uri) async {
  if (uri.host.isEmpty || !{'https', 'http'}.contains(uri.scheme)) {
    throw const FormatException('补丁需要完整的 HTTP 或 HTTPS 地址');
  }
  final client = HttpClient();
  try {
    return await _readPatch(client, uri).timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}

Future<Uint8List> _readPatch(HttpClient client, Uri uri) async {
  final request = await client.getUrl(uri);
  request.followRedirects = false;
  request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    throw HttpException('补丁服务器返回 HTTP ${response.statusCode}');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (bytes.length + chunk.length > 4 * 1024 * 1024) {
      throw const FormatException('补丁超过 4 MiB');
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

class MainApp extends StatelessWidget {
  const MainApp({super.key});

  @override
  Widget build(BuildContext context) =>
      const MaterialApp(debugShowCheckedModeBanner: false, home: HomePage());
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) =>
      const Scaffold(backgroundColor: Colors.black);
}
