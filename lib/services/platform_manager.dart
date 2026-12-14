import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';

import '../src/evc/runtime.dart';
import '../src/host_channel.dart';
import '../src/patch_signature.dart';

enum PlatformResult { success, skipped, downloadFailed, loadFailed, initFailed }

/// One startup per application lifetime. A completed result is final, including
/// on network failure, so returning from Settings cannot start a second round.
class PlatformManager {
  PlatformManager({
    this.publisherKey = platformPublisherKey,
    this.initializationTimeout = const Duration(seconds: 15),
  });

  static const _attempts = 3;
  static const _downloadTimeout = Duration(seconds: 5);
  static const _retryDelay = Duration(seconds: 1);
  static const _maxBytes = 4 * 1024 * 1024;

  final String publisherKey;
  final Duration initializationTimeout;
  Future<PlatformResult>? _started;
  PlatformModule? _module;
  HttpClient? _client;
  bool _disposed = false;
  bool _enableLog = false;

  Future<PlatformResult> initialize() => _started ??= _run();

  Future<PlatformResult> _run() async {
    if (_disposed || !isIosRunner) return PlatformResult.skipped;
    var failure = PlatformResult.initFailed;
    try {
      final runner = await hostChannel
          .invokeMapMethod<String, String>('getRunnerConfiguration')
          .timeout(_downloadTimeout);
      final address = runner?['PlatformPatchURL']?.trim() ?? '';
      if (_disposed || runner == null || address.isEmpty) {
        return PlatformResult.skipped;
      }
      _enableLog = runner['EnableDebugLog'] == 'true';
      failure = PlatformResult.downloadFailed;
      final uri = Uri.parse(address);
      if (uri.host.isEmpty || !{'https', 'http'}.contains(uri.scheme)) {
        return failure;
      }
      final bytes = await _download(uri);
      if (bytes == null || _disposed) return failure;

      // A complete response leaves the retry loop permanently.
      failure = PlatformResult.loadFailed;
      final module = await _load(bytes, uri, runner);
      if (_disposed) {
        await module.dispose();
        return PlatformResult.skipped;
      }
      _module = module;
      failure = PlatformResult.initFailed;
      if (_enableLog) {
        debugPrint('[platform] Loaded platform.evc. Starting initialization.');
      }
      await module.initialization(timeout: initializationTimeout);
      return PlatformResult.success;
    } catch (error) {
      if (_enableLog) {
        debugPrint('[platform] ${failure.name} (${error.runtimeType})');
      }
      await _releaseModule();
      return failure;
    }
  }

  Future<Uint8List?> _download(Uri uri) async {
    for (var attempt = 1; attempt <= _attempts && !_disposed; attempt++) {
      try {
        final client = _client = HttpClient();
        return await _readPatch(client, uri).timeout(_downloadTimeout);
      } catch (error) {
        if (_enableLog) {
          final reason = error is SocketException
              ? 'SocketException: ${error.osError ?? error.message}'
              : error.runtimeType.toString();
          debugPrint(
            '[platform] Patch download failed ($attempt/$_attempts) for ${uri.origin} ($reason)',
          );
        }
        if (_disposed || attempt == _attempts || error is FormatException) {
          return null;
        }
      } finally {
        _client?.close(force: true);
        _client = null;
      }
      await Future<void>.delayed(_retryDelay);
    }
    return null;
  }

  Future<Uint8List> _readPatch(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Patch server returned HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxBytes) {
        throw const FormatException('Patch exceeds 4 MiB');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<PlatformModule> _load(
    Uint8List file,
    Uri uri,
    Map<String, String> runner,
  ) async {
    if (uri.scheme == 'https') {
      try {
        return PlatformModule.load(file, runner);
      } on FormatException {
        // Signed distributions have a trailing signature beyond the raw EVC.
      }
    }
    final payload = await verifySignedPatch(file, publisherKey);
    return PlatformModule.load(payload, runner);
  }

  Future<void> _releaseModule() async {
    final module = _module;
    _module = null;
    await module?.dispose();
  }

  Future<void> dispose() async {
    _disposed = true;
    _client?.close(force: true);
    await _releaseModule();
  }
}
