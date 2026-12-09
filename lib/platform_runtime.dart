import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/services.dart';

import 'host_api.dart' as host;

class PlatformRuntime {
  PlatformRuntime({
    this.appId = const String.fromEnvironment('FACEBOOK_APP_ID'),
    this.clientToken = const String.fromEnvironment('FACEBOOK_CLIENT_TOKEN'),
  });

  final String appId;
  final String clientToken;
  late final Future<Runtime> _runtime = _load();
  late final Future<void> _facebookReady = _initializeFacebook();

  Future<Runtime> _load() async {
    final bytecode = await rootBundle.load('assets/platform.evc');
    return Runtime(bytecode)
      ..registerBridgeFunc(host.hostLibrary, 'openWebView', (_, __, args) {
        final settings = Map<String, Object>.from(args[1]!.$reified as Map);
        return $Future.wrap(
          host.openWebView(args[0]!.$value as String, settings),
        );
      })
      ..registerBridgeFunc(host.hostLibrary, 'initializeFacebook', (
        _,
        __,
        args,
      ) {
        return $Future.wrap(
          host.initializeFacebook(
            args[0]!.$value as String,
            args[1]!.$value as String,
          ),
        );
      })
      ..registerBridgeFunc(host.hostLibrary, 'logFacebookEvent', (_, __, args) {
        final parameters = Map<String, Object>.from(args[1]!.$reified as Map);
        return $Future.wrap(
          host.logFacebookEvent(args[0]!.$value as String, parameters),
        );
      });
  }

  Future<void> _call(String name, List<Object> arguments) async {
    final runtime = await _runtime;
    final boxed = [
      for (final argument in arguments) runtime.wrap(argument, recursive: true),
    ];
    final result =
        runtime.executeLib('package:platform/main.dart', name, boxed)
            as $Future;
    await result.$value;
  }

  Future<void> openFullScreenWebView() => _call('openFullScreenWebView', []);

  Future<void> initializeFacebook() => _facebookReady;

  Future<void> _initializeFacebook() async {
    if (appId.isEmpty || clientToken.isEmpty) {
      throw PlatformException(
        code: 'facebook_not_configured',
        message: '缺少 FACEBOOK_APP_ID 或 FACEBOOK_CLIENT_TOKEN。',
      );
    }
    await _call('initializeFacebook', [appId, clientToken]);
  }

  Future<void> logFacebookEvent(
    String name,
    Map<String, Object> parameters,
  ) async {
    await initializeFacebook();
    await _call('logFacebookEvent', [name, parameters]);
  }
}
