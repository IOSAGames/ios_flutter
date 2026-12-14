import '../src/host_channel.dart';

/// Both callers use the same native WebViewController. Only the platform
/// window may inject its script and send messages to the module.
abstract final class WebViewService {
  static Future<void> open({required String url, bool showCloseButton = true}) {
    if (!isIosRunner) throw UnsupportedError('WebView requires the iOS Runner');
    return hostChannel.invokeMethod<void>('presentHostWebPage', {
      'url': url,
      'showCloseButton': showCloseButton,
    });
  }

  static Future<void> presentPlatform({
    required String session,
    required String url,
    required Map settings,
    required String script,
  }) async {
    if (!isIosRunner) return;
    await hostChannel.invokeMethod<void>('presentWebPage', {
      'session': session,
      'url': url,
      'settings': settings,
      'script': script,
    });
  }

  static Future<void> dismissPlatform(String session) async {
    if (!isIosRunner) return;
    await hostChannel.invokeMethod<void>('dismissPlatformWebPage', {
      'session': session,
    });
  }
}
