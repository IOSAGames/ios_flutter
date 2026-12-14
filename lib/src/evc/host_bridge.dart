import 'dart:async';

import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:flutter/services.dart';

import '../../services/music_service.dart';
import '../../services/webview_service.dart';
import '../host_channel.dart';

/// Native capabilities available to one loaded module.
final class RunnerHost {
  RunnerHost(this._runtime);

  static int _nextId = 0;
  static RunnerHost? _channelOwner;
  final Runtime _runtime;
  final String _session =
      '${DateTime.now().microsecondsSinceEpoch}-${_nextId++}';
  bool _closed = false;
  bool _presented = false;
  EvalCallable? _callback;
  Future<int>? _tracking;
  void Function(bool waiting)? onTrackingWait;

  bool get handlesWebMessages =>
      identical(_channelOwner, this) && _callback != null;

  Map<String, Function> get capabilities => {
    'requestTrackingAuthorization': _requestTrackingAuthorization,
    'initializeFacebook': _initializeFacebook,
    'presentWebPage': _presentWebPage,
    'registerPostMessage': _registerPostMessage,
    'pauseHostMusic': _pauseHostMusic,
    'resumeHostMusic': _resumeHostMusic,
  };

  void _checkOpen() {
    if (_closed) throw StateError('Module disposed');
  }

  Future<int> _requestTrackingAuthorization() {
    _checkOpen();
    return _tracking ??= _authorize();
  }

  Future<int> _authorize() async {
    if (!isIosRunner) return 0;
    onTrackingWait?.call(true);
    try {
      final status = await hostChannel.invokeMethod<int>(
        'requestTrackingAuthorization',
      );
      return status ?? 0;
    } catch (_) {
      // An unavailable authorization API never grants permission.
      return 0;
    } finally {
      onTrackingWait?.call(false);
    }
  }

  Future<String> _initializeFacebook(String id, String token) async {
    _checkOpen();
    try {
      if (isIosRunner) {
        await hostChannel.invokeMethod<void>('initializeFacebook', {
          'appId': id,
          'clientToken': token,
        });
      }
      return '';
    } on PlatformException catch (error) {
      return error.code;
    }
  }

  Future<void> _pauseHostMusic() async {
    _checkOpen();
    MusicService.instance.pauseFor(this);
  }

  Future<void> _resumeHostMusic() async {
    _checkOpen();
    MusicService.instance.resumeFor(this);
  }

  Future<void> _presentWebPage(String url, Map settings, String script) async {
    _checkOpen();
    _listen();
    _presented = true;
    try {
      await WebViewService.presentPlatform(
        session: _session,
        url: url,
        settings: settings,
        script: script,
      );
    } catch (_) {
      MusicService.instance.resumeFor(this);
      rethrow;
    }
  }

  void _registerPostMessage(EvalCallable callback) {
    _checkOpen();
    _callback = callback;
    _listen();
  }

  void _listen() {
    if (identical(_channelOwner, this)) return;
    _channelOwner = this;
    hostChannel.setMethodCallHandler((call) async {
      if (_closed) return null;
      if (call.method == 'platformWebPageClosed') {
        if (call.arguments == _session) {
          _presented = false;
          MusicService.instance.resumeFor(this);
        }
        return null;
      }
      if (call.method != 'webMessage') {
        throw MissingPluginException(call.method);
      }
      final message = call.arguments;
      final callback = _callback;
      if (message is! Map || callback == null) return null;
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
    if (_closed) return;
    _closed = true;
    onTrackingWait = null;
    _callback = null;
    MusicService.instance.resumeFor(this);
    if (identical(_channelOwner, this)) {
      hostChannel.setMethodCallHandler(null);
      _channelOwner = null;
    }
    if (_presented) {
      // Do not hold startup hostage to a native presentation that timed out.
      unawaited(
        WebViewService.dismissPlatform(_session).catchError((Object _) {}),
      );
    }
  }
}
