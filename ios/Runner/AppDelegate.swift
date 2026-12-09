import Flutter
import UIKit
import FacebookCore

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  private var facebookInitialized = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    self.launchOptions = launchOptions
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "ios_flutter/host", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else {
          result(FlutterError(code: "host_unavailable", message: "Host is unavailable.", details: nil))
          return
        }
        self.handle(call, result: result)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "openWebView":
      guard let address = arguments["url"] as? String,
            let url = URL(string: address), url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty else {
        result(FlutterError(code: "invalid_url", message: "Expected an HTTPS URL.", details: nil))
        return
      }
      guard let settings = WebViewSettings(arguments["settings"]) else {
        result(FlutterError(code: "invalid_settings", message: "Invalid WebView settings.", details: nil))
        return
      }
      guard let presenter = window?.rootViewController, presenter.viewIfLoaded?.window != nil else {
        result(FlutterError(code: "host_unavailable", message: "No active window.", details: nil))
        return
      }
      if presenter.presentedViewController is WebViewController {
        result(nil)
        return
      }
      guard presenter.presentedViewController == nil else {
        result(FlutterError(code: "host_busy", message: "Another presentation is active.", details: nil))
        return
      }
      let browser = WebViewController(url: url, settings: settings)
      presenter.present(browser, animated: true) { result(nil) }

    case "initializeFacebook":
      guard let appID = arguments["appId"] as? String, !appID.isEmpty,
            let token = arguments["clientToken"] as? String, !token.isEmpty,
            Bundle.main.object(forInfoDictionaryKey: "FacebookAppID") as? String == appID,
            Bundle.main.object(forInfoDictionaryKey: "FacebookClientToken") as? String == token else {
        result(FlutterError(code: "facebook_not_configured", message: "Check the Facebook build configuration.", details: nil))
        return
      }
      if !facebookInitialized {
        _ = ApplicationDelegate.shared.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
        facebookInitialized = true
      }
      result(nil)

    case "logFacebookEvent":
      guard facebookInitialized else {
        result(FlutterError(code: "facebook_not_configured", message: "Initialize Facebook before logging events.", details: nil))
        return
      }
      guard let name = arguments["name"] as? String, !name.isEmpty,
            let parameters = arguments["parameters"] as? [String: Any],
            parameters.values.allSatisfy({ $0 is String || $0 is NSNumber }) else {
        result(FlutterError(code: "invalid_event", message: "Expected an event name and string or numeric parameter values.", details: nil))
        return
      }
      var values: [AppEvents.ParameterName: Any] = [:]
      for (key, value) in parameters { values[AppEvents.ParameterName(rawValue: key)] = value }
      AppEvents.shared.logEvent(AppEvents.Name(rawValue: name), parameters: values)
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
