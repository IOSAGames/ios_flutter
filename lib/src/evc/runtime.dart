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
  Future<void>? _disposed;

  bool get handlesWebMessages => _host.handlesWebMessages;

  Future<void> initialization() {
    if (_disposed != null) return Future.error(StateError('Module disposed'));
    return _started ??= _initialize();
  }

  Future<void> _initialize() async {
    await _runtime.executeLib(
      moduleLibrary,
      moduleEntrypoint,
      arguments: {'host': _host.capabilities, 'configuration': _configuration},
    );
  }

  Future<void> dispose() => _disposed ??= _dispose();

  Future<void> _dispose() async {
    try {
      await _started;
    } catch (_) {
      // initialization() already delivered the entrypoint failure.
    }
    _host.close();
  }
}
