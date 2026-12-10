import 'dart:typed_data';

import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';

import 'contract.dart';
import 'host_bridge.dart';

final class PlatformModule {
  PlatformModule._(this._runtime, this._entrypoint);

  factory PlatformModule.load(
    ByteData bytecode,
    Map<String, String> configuration,
  ) {
    final runtime = _ModuleRuntime(bytecode);
    RunnerHost(configuration).bind(runtime);
    final entrypoint = runtime.resolve(moduleLibrary, moduleEntrypoint);
    return PlatformModule._(runtime, entrypoint);
  }

  final _ModuleRuntime _runtime;
  final int _entrypoint;
  Future<void>? _started;

  Future<void> initialization() => _started ??= _invoke();

  Future<void> _invoke() async {
    final result = _runtime.execute(_entrypoint) as $Future;
    await result.$value;
  }
}

// dart_eval 0.8.3 resolves a library symbol and immediately calls execute().
// Capture that resolved address during linking, before any module code runs.
final class _ModuleRuntime extends Runtime {
  _ModuleRuntime(super.bytecode);

  bool _resolving = false;

  int resolve(String library, String method) {
    _resolving = true;
    try {
      return executeLib(library, method) as int;
    } finally {
      _resolving = false;
    }
  }

  @override
  dynamic execute(int entrypoint) {
    if (_resolving) return RangeError.checkValidIndex(entrypoint, pr);
    return super.execute(entrypoint);
  }
}
