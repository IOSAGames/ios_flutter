import 'package:quickjs_engine/quickjs_engine.dart';

import 'bundle.dart';
import 'host_bridge.dart';

// Keep module resolution inside the downloaded bundle. Skip the plugin's
// global message channels and browser polyfills; the entry receives its host.
class _ModuleEngine extends QuickJsRuntime2 {
  _ModuleEngine(Map<String, String> modules)
    : super(
        memoryLimit: 32 * 1024 * 1024,
        moduleHandler: (name) =>
            modules[name] ?? (throw FormatException('Missing module: $name')),
      );

  @override
  JavascriptRuntime init() => this;
}

class PlatformModule {
  PlatformModule._(this._engine, this._entry, this._host);

  final QuickJsRuntime2 _engine;
  final JSInvokable _entry;
  final RunnerHost _host;
  Future<void>? _started;
  Future<void>? _disposed;

  bool get handlesWebMessages => _host.handlesWebMessages;

  static Future<PlatformModule> load(
    List<int> bytes,
    Map<String, String> configuration,
  ) async {
    final engine = _ModuleEngine(decodePlatformBundle(bytes));
    try {
      engine.port.listen((_) => engine.executePendingJob());
      final link = engine.evaluate(
        "import { initialization } from './main.js'; globalThis.__platformEntry = initialization;",
        name: 'runner.js',
        evalFlags: JSEvalFlag.MODULE,
      );
      if (link.isError) throw FormatException(link.stringResult);
      final linked = link.rawResult;
      if (linked is Future) {
        await linked.timeout(const Duration(seconds: 5));
      }
      final entry = engine.evaluate('globalThis.__platformEntry').rawResult;
      if (entry is! JSInvokable) {
        JSRef.freeRecursive(entry);
        throw const FormatException('Missing initialization function');
      }
      return PlatformModule._(engine, entry, RunnerHost(configuration));
    } catch (_) {
      engine.dispose();
      rethrow;
    }
  }

  Future<void> initialization() {
    if (_disposed != null) return Future.error(StateError('Module disposed'));
    return _started ??= Future.sync(() async {
      final result = await _entry.invoke([_host.capabilities]);
      JSRef.freeRecursive(result);
    });
  }

  Future<void> dispose() => _disposed ??= _dispose();

  Future<void> _dispose() async {
    try {
      await _started;
    } catch (_) {
      // The caller of initialization receives the entry error.
    }
    await _host.close();
    _entry.free();
    _engine.dispose();
  }
}
