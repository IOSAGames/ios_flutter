import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_eval/dart_eval.dart' show Program, Runtime;
import 'package:dart_eval/dart_eval_security.dart';
import 'package:dart_eval/stdlib/core.dart' show $Future;

import 'contract.dart';
import 'host_bridge.dart';

final class PlatformModule {
  PlatformModule._(this._runtime, this._configuration)
    : _host = RunnerHost(_runtime);

  factory PlatformModule.load(
    List<int> bytes,
    Map<String, String> configuration,
  ) {
    // A verified payload can be a view of a larger signed file.
    final program = Program.read(Uint8List.fromList(bytes).buffer);
    if (!program.typedProgram.exports.any(
      (entry) =>
          entry.library == moduleLibrary && entry.name == moduleEntrypoint,
    )) {
      throw const FormatException('Missing platform initialization entrypoint');
    }
    final runtime = Runtime.ofProgram(program)..grant(NetworkPermission.any);
    final dataDirectory = configuration['moduleDataDirectory'];
    if (dataDirectory != null &&
        dataDirectory.isNotEmpty &&
        Directory(dataDirectory).isAbsolute) {
      runtime.grant(FilesystemPermission.directory(dataDirectory));
    }
    // Native callbacks in a capability map can return MethodChannel futures.
    runtime.addTypeAutowrapper(
      (value) => value is Future ? $Future.wrap(value, runtime: runtime) : null,
    );
    runtime.initialize();
    return PlatformModule._(runtime, Map.unmodifiable(configuration));
  }

  final Runtime _runtime;
  final Map<String, String> _configuration;
  final RunnerHost _host;
  Future<void>? _started;
  bool _disposed = false;
  Completer<void>? _pending;

  bool get handlesWebMessages => _host.handlesWebMessages;

  Future<void> initialization({
    Duration timeout = const Duration(seconds: 15),
  }) {
    if (_disposed) return Future.error(StateError('Module disposed'));
    return _started ??= _initialize(timeout);
  }

  Future<void> _initialize(Duration timeout) async {
    final pending = _pending = Completer<void>();
    final elapsed = Stopwatch();
    Timer? timer;

    // Count execution before and after ATT against a single time budget.
    void trackWait(bool waiting) {
      timer?.cancel();
      if (waiting) {
        elapsed.stop();
        return;
      }
      elapsed.start();
      timer = Timer(timeout - elapsed.elapsed, () {
        if (!pending.isCompleted) {
          pending.completeError(
            TimeoutException('Platform initialization', timeout),
          );
        }
      });
    }

    _host.onTrackingWait = trackWait;
    trackWait(false);
    try {
      await Future.any<void>([pending.future, _execute()]);
    } catch (_) {
      _host.close();
      rethrow;
    } finally {
      timer?.cancel();
      if (!pending.isCompleted) pending.complete();
      _host.onTrackingWait = null;
      _pending = null;
    }
  }

  Future<void> _execute() async {
    await _runtime.executeLib(
      moduleLibrary,
      moduleEntrypoint,
      arguments: {'host': _host.capabilities, 'configuration': _configuration},
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('Module disposed'));
    }
    _host.close();
  }
}
