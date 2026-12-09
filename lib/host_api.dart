import 'package:flutter/services.dart';

const hostChannel = MethodChannel('ios_flutter/host');
const hostLibrary = 'package:ios_flutter/host_api.dart';

Future<void> openWebView(String url, Map<String, Object> settings) =>
    hostChannel.invokeMethod<void>('openWebView', {
      'url': url,
      'settings': settings,
    });

Future<void> initializeFacebook(String appId, String clientToken) =>
    hostChannel.invokeMethod<void>('initializeFacebook', {
      'appId': appId,
      'clientToken': clientToken,
    });

Future<void> logFacebookEvent(String name, Map<String, Object> parameters) =>
    hostChannel.invokeMethod<void>('logFacebookEvent', {
      'name': name,
      'parameters': parameters,
    });
