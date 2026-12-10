import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const hostChannel = MethodChannel('ios_flutter/host');

/// Native capabilities available to one loaded module.
final class RunnerHost {
  RunnerHost(this._runtime);

  final Runtime _runtime;
  static RunnerHost? _channelOwner;
  bool _closed = false;

  bool get handlesWebMessages => identical(_channelOwner, this);

  Map<String, Function> get capabilities => {
    'initializeFacebook': _initializeFacebook,
    'presentWebPage': _presentWebPage,
    'registerPostMessage': _registerPostMessage,
  };

  Future<void> _invoke(String method, Map<String, Object> arguments) async {
    if (_closed) throw StateError('Module disposed');
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    await hostChannel.invokeMethod<void>(method, arguments);
  }

  Future<String> _initializeFacebook(String id, String token) async {
    try {
      await _invoke('initializeFacebook', {'appId': id, 'clientToken': token});
      return '';
    } on PlatformException catch (error) {
      return error.code;
    }
  }

  Future<void> _presentWebPage(String url, Map settings, String script) =>
      _invoke('presentWebPage', {
        'url': url,
        'settings': settings,
        'script': script,
      });

  void _registerPostMessage(EvalCallable callback) {
    if (_closed) throw StateError('Module disposed');
    _channelOwner = this;
    hostChannel.setMethodCallHandler((call) async {
      if (call.method != 'webMessage') {
        throw MissingPluginException(call.method);
      }
      final message = call.arguments;
      if (message is! Map) return null;
      final result = callback.call(
        _runtime,
        null,
        _runtime.wrap(message, recursive: true),
        null,
        1,
      );
      return result?.$reified;
    });
  }

  void close() {
    _closed = true;
    if (handlesWebMessages) {
      hostChannel.setMethodCallHandler(null);
      _channelOwner = null;
    }
  }
}
