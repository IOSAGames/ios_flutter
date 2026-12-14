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
  void Function(String)? _log;

  Future<PlatformResult> initialize() => _started ??= _run();

  PlatformResult _finish(PlatformResult result) {
    _log?.call('[startup] Platform result=${result.name}');
    return result;
  }

  Future<PlatformResult> _run() async {
    if (_disposed || !isIosRunner) return PlatformResult.skipped;
    final clock = Stopwatch()..start();
    var failure = PlatformResult.initFailed;
    try {
      final runner = await hostChannel
          .invokeMapMethod<String, String>('getRunnerConfiguration')
          .timeout(_downloadTimeout);
      if (runner == null) return PlatformResult.skipped;
      if (runner['EnableDebugLog'] == 'true') {
        _log = (message) => debugPrint(
          '[platform] [host +${clock.elapsedMilliseconds}ms] $message',
        );
        _log?.call('[startup] Received Runner configuration');
      }
      final address = runner['PlatformPatchURL']?.trim() ?? '';
      if (_disposed || address.isEmpty) {
        _log?.call(
          _disposed
              ? '[startup] Manager disposed before download'
              : '[startup] PlatformPatchURL is empty',
        );
        return _finish(PlatformResult.skipped);
      }
      failure = PlatformResult.downloadFailed;
      _log?.call('[download] Validating PlatformPatchURL');
      final uri = Uri.parse(address);
      if (uri.host.isEmpty || !{'https', 'http'}.contains(uri.scheme)) {
        _log?.call('[download] Expected an HTTP or HTTPS server');
        return _finish(failure);
      }
      final bytes = await _download(uri);
      if (bytes == null || _disposed) return _finish(failure);

      // A complete response leaves the retry loop permanently.
      failure = PlatformResult.loadFailed;
      final module = await _load(bytes, uri, runner);
      if (_disposed) {
        await module.dispose();
        return _finish(PlatformResult.skipped);
      }
      _module = module;
      failure = PlatformResult.initFailed;
      _log?.call(
        '[init] Loaded platform.evc. Starting initialization '
        '(timeout=${initializationTimeout.inMilliseconds}ms excluding ATT)',
      );
      await module.initialization(timeout: initializationTimeout);
      _log?.call('[init] Module initialization completed');
      return _finish(PlatformResult.success);
    } catch (error) {
      _log?.call('[startup] ${failure.name} (${error.runtimeType})');
      await _releaseModule();
      return _finish(failure);
    }
  }

  Future<Uint8List?> _download(Uri uri) async {
    for (var attempt = 1; attempt <= _attempts && !_disposed; attempt++) {
      try {
        _log?.call(
          '[download] GET ${uri.origin} ($attempt/$_attempts, '
          'timeout=${_downloadTimeout.inMilliseconds}ms, limit=$_maxBytes bytes)',
        );
        final client = _client = HttpClient();
        final bytes = await _readPatch(client, uri).timeout(_downloadTimeout);
        _log?.call(
          '[download] Received ${bytes.length} bytes ($attempt/$_attempts)',
        );
        return bytes;
      } catch (error) {
        final reason = error is SocketException && error.osError != null
            ? 'SocketException: ${error.osError}'
            : error.runtimeType.toString();
        _log?.call(
          '[download] Patch download failed ($attempt/$_attempts) '
          'for ${uri.origin} ($reason)',
        );
        final stopReason = switch (error) {
          _ when _disposed => 'Manager disposed',
          FormatException() => 'Invalid patch format',
          _ when attempt == _attempts => 'Attempts exhausted',
          _ => null,
        };
        if (stopReason != null) {
          _log?.call('[download] Stopping downloads. $stopReason');
          return null;
        }
      } finally {
        _client?.close(force: true);
        _client = null;
      }
      _log?.call('[download] Retrying in ${_retryDelay.inMilliseconds}ms');
      await Future<void>.delayed(_retryDelay);
    }
    return null;
  }

  Future<Uint8List> _readPatch(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close();
    _log?.call('[download] HTTP ${response.statusCode}');
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Patch server returned HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxBytes) {
        _log?.call('[download] Patch exceeds $_maxBytes bytes');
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
        _log?.call('[load] Checking HTTPS response for raw EVC');
        return PlatformModule.load(file, runner, log: _log);
      } on FormatException {
        _log?.call('[load] Raw EVC rejected. Checking signed distribution');
      }
    }
    _log?.call('[load] Verifying Ed25519 publisher signature');
    final Uint8List payload;
    try {
      payload = await verifySignedPatch(file, publisherKey);
    } on FormatException {
      _log?.call('[load] Signature verification failed');
      rethrow;
    }
    _log?.call(
      '[load] Signature verified. EVC payload=${payload.length} bytes',
    );
    return PlatformModule.load(payload, runner, log: _log);
  }

  Future<void> _releaseModule() async {
    final module = _module;
    _module = null;
    if (module == null) return;
    _log?.call('[cleanup] Releasing module');
    await module.dispose();
    _log?.call('[cleanup] Module released');
  }

  Future<void> dispose() async {
    _log?.call('[cleanup] Disposing platform manager');
    _disposed = true;
    _client?.close(force: true);
    await _releaseModule();
  }
}
