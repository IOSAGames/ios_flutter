import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quickjs_engine/quickjs_engine.dart';

import 'transport.dart';

const hostChannel = MethodChannel('ios_flutter/host');
bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

final class RunnerHost {
  RunnerHost(Map<String, String> configuration)
    : _runner = Map.unmodifiable(configuration);
  final Map<String, String> _runner;

  final _random = Random.secure();
  JSInvokable? _messageHandler;
  static RunnerHost? _channelOwner;
  bool get handlesWebMessages => _messageHandler != null;
  bool _closed = false;
  int _pending = 0;
  Completer<void>? _idle;

  Future<T> _track<T>(Future<T> Function() call) {
    if (_closed) throw StateError('Host closed');
    _pending++;
    return Future<T>.sync(call).whenComplete(() {
      if (--_pending == 0) _idle?.complete();
    });
  }

  Map<String, Function> get capabilities => {
    if (_runner['EnableDebugLog'] == 'true') 'log': _debugLog,
    'randomBytes16': () => List.generate(16, (_) => _random.nextInt(256)),
    'readDeviceInfo': () => _track(_readDeviceInfo),
    // Published patches call this bridge name for both HTTP and HTTPS URLs.
    'sendHttpsPost': (String url, String type, String body) =>
        _track(() => sendHttpPost(url, type, body)),
    'startupValues': _startupValues,
    'saveWebAddress': (String url) => _track(() => _saveWebAddress(url)),
    'prepareFacebook': (String id, String token) =>
        _track(() => _prepareFacebook(id, token)),
    'parseUrl': _parseUrl,
    'registerPostMessage': _registerPostMessage,
    'presentWebPage': (String url, Map settings, String script) => _track(
      () => _presentWebPage(url, Map<String, Object>.from(settings), script),
    ),
  };

  Map<String, Object>? _parseUrl(String value) {
    try {
      final uri = Uri.parse(value);
      return {
        'url': uri.toString(),
        'host': uri.host,
        'scheme': uri.scheme,
        'port': uri.port,
        'userInfo': uri.userInfo,
      };
    } on FormatException {
      return null;
    }
  }

  void _debugLog(String message) {
    if (_runner['EnableDebugLog'] == 'true') {
      debugPrint('[platform] $message');
    }
  }

  void _logFailure(String operation, PlatformException error) {
    _debugLog('$operation（${error.code}）');
  }

  Future<Map<String, String>> _readDeviceInfo() async {
    if (_ios) {
      try {
        final info = await hostChannel.invokeMapMethod<String, String>(
          'getDeviceInfo',
        );
        if (info != null) return info;
      } on PlatformException catch (error) {
        _logFailure('读取设备信息失败', error);
      }
    }
    final locale = PlatformDispatcher.instance.locale;
    final offset = DateTime.now().timeZoneOffset.inMinutes;
    final hours = (offset.abs() ~/ 60).toString().padLeft(2, '0');
    final minutes = (offset.abs() % 60).toString().padLeft(2, '0');
    return {
      'language': locale.toLanguageTag(),
      'region': locale.countryCode ?? 'CN',
      'timezone': 'UTC${offset < 0 ? '-' : '+'}$hours:$minutes',
    };
  }

  Map<String, String> _startupValues() => {
    'PrivacyUrl': _runner['PrivacyUrl'] ?? '',
    'FacebookAppID': _runner['FacebookAppID'] ?? '',
    'FacebookClientToken': _runner['FacebookClientToken'] ?? '',
    'TestUserID': _runner['TestUserID'] ?? '',
    'cachedWebAddress': _runner['cachedWebAddress'] ?? '',
  };

  void _registerPostMessage(JSInvokable callback) {
    if (_closed) throw StateError('Host closed');
    callback.dup();
    _messageHandler?.free();
    _messageHandler = callback;
    _channelOwner = this;
    hostChannel.setMethodCallHandler((call) async {
      if (call.method != 'webMessage') {
        throw MissingPluginException(call.method);
      }
      final body = call.arguments;
      if (body is! Map) return null;
      return _messageHandler?.invoke([body]);
    });
  }

  Future<void> close() async {
    _closed = true;
    if (identical(_channelOwner, this)) {
      hostChannel.setMethodCallHandler(null);
      _channelOwner = null;
    }
    _messageHandler?.free();
    _messageHandler = null;
    if (_pending > 0) {
      _idle = Completer<void>();
      await _idle!.future;
    }
    // Let the FFI bridge settle and release any fire-and-forget host promises.
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _prepareFacebook(String appId, String clientToken) async {
    if (!_ios) return;
    try {
      await hostChannel.invokeMethod<void>('initializeFacebook', {
        'appId': appId,
        'clientToken': clientToken,
      });
      _debugLog('Facebook SDK 原生初始化调用已完成');
    } on PlatformException catch (error) {
      _logFailure('Facebook SDK 初始化失败', error);
    }
  }

  Future<void> _saveWebAddress(String url) async {
    if (!_ios) return;
    try {
      await hostChannel.invokeMethod<void>('saveWebAddress', url);
    } on PlatformException catch (error) {
      _logFailure('保存网页地址失败', error);
    }
  }

  Future<void> _presentWebPage(
    String url,
    Map<String, Object> settings,
    String script,
  ) async {
    if (!_ios) return;
    await hostChannel.invokeMethod<void>('presentWebPage', {
      'url': url,
      'settings': settings,
      'script': script,
    });
  }
}
