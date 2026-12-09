import 'package:ios_flutter/host_api.dart' as host;

import 'webview_settings.dart';

Future<void> openFullScreenWebView() =>
    host.openWebView(webViewUrl, webViewSettings);

Future<void> initializeFacebook(String appId, String clientToken) =>
    host.initializeFacebook(appId, clientToken);

Future<void> logFacebookEvent(String name, Map<String, Object> parameters) =>
    host.logFacebookEvent(name, parameters);
