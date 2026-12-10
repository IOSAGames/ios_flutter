import 'dart:convert';
import 'dart:math';

import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'contract.dart';
import 'transport.dart';

const hostChannel = MethodChannel('ios_flutter/host');
bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

final class RunnerHost {
  RunnerHost(Map<String, String> configuration)
    : _runner = Map.unmodifiable(configuration);
  final Map<String, String> _runner;

  void bind(Runtime runtime) {
    final random = Random.secure();
    runtime
      ..registerBridgeFunc(bridgeLibrary, 'tryDecodeJson', (rt, _, args) {
        try {
          return rt.wrap(
            jsonDecode(args[0]!.$value as String),
            recursive: true,
          );
        } on FormatException {
          return $null();
        }
      })
      ..registerBridgeFunc(
        bridgeLibrary,
        'randomBytes16',
        (rt, _, __) => rt.wrap(
          List.generate(16, (_) => random.nextInt(256)),
          recursive: true,
        ),
      )
      ..registerBridgeFunc(bridgeLibrary, 'registerPostMessage', (
        runtime,
        _,
        args,
      ) {
        final callback = args[0] as EvalCallable;
        _registerPostMessage((message) {
          final result = callback.call(runtime, null, [
            runtime.wrap(message, recursive: true),
          ]);
          return Map<String, Object>.from(result!.$reified as Map);
        });
        return null;
      })
      ..registerBridgeFunc(
        bridgeLibrary,
        'readDeviceInfo',
        (runtime, _, __) => $Future.wrap(
          _readDeviceInfo().then((info) => runtime.wrap(info, recursive: true)),
        ),
      )
      ..registerBridgeFunc(
        bridgeLibrary,
        'sendHttpsPost',
        (rt, _, args) => $Future.wrap(
          sendHttpsPost(
            args[0]!.$value as String,
            args[1]!.$value as String,
            args[2]!.$value as String,
          ).then((response) => rt.wrap(response, recursive: true)),
        ),
      )
      ..registerBridgeFunc(
        bridgeLibrary,
        'startupValues',
        (rt, _, __) => rt.wrap(_startupValues(), recursive: true),
      )
      ..registerBridgeFunc(
        bridgeLibrary,
        'saveWebAddress',
        (_, __, args) =>
            $Future.wrap(_saveWebAddress(args[0]!.$value as String)),
      )
      ..registerBridgeFunc(
        bridgeLibrary,
        'prepareFacebook',
        (_, __, args) => $Future.wrap(
          _prepareFacebook(
            args[0]!.$value as String,
            args[1]!.$value as String,
          ),
        ),
      )
      ..registerBridgeFunc(
        bridgeLibrary,
        'presentWebPage',
        (_, __, args) => $Future.wrap(
          _presentWebPage(
            args[0]!.$value as String,
            Map<String, Object>.from(args[1]!.$reified as Map),
            args[2]!.$value as String,
          ),
        ),
      );
  }

  void _logFailure(String operation, Object error) {
    if (_runner['EnableUnityLog'] == 'true') {
      debugPrint('$operation：${error.runtimeType}');
    }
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

  void _registerPostMessage(
    Map<String, Object> Function(Map<Object?, Object?>) dispatch,
  ) {
    hostChannel.setMethodCallHandler((call) async {
      if (call.method != 'webMessage') {
        throw MissingPluginException(call.method);
      }
      final body = call.arguments;
      return body is Map ? dispatch(body) : null;
    });
  }

  Future<void> _prepareFacebook(String appId, String clientToken) async {
    if (!_ios) return;
    try {
      await hostChannel.invokeMethod<void>('initializeFacebook', {
        'appId': appId,
        'clientToken': clientToken,
      });
    } on PlatformException catch (error) {
      _logFailure('Facebook 初始化失败', error);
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
