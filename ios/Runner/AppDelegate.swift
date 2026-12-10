import AppTrackingTransparency
import FacebookCore
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  private var facebookInitialized = false
  private var trackingWaiters: [FlutterResult] = []
  private var requestingTracking = false
  private var hostChannel: FlutterMethodChannel?
  private let cachedAddressKey = "platform.lastWebAddress"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    self.launchOptions = launchOptions
    NotificationCenter.default.addObserver(self, selector: #selector(onActive),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ios_flutter/host") else { return }
    let channel = FlutterMethodChannel(name: "ios_flutter/host", binaryMessenger: registrar.messenger())
    hostChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "host_unavailable", message: "Host is unavailable.", details: nil))
        return
      }
      self.handle(call, result: result, presenter: registrar.viewController)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult, presenter: UIViewController?) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "requestTrackingAuthorization":
      trackingWaiters.append(result)
      resolveTrackingAuthorization()

    case "getRunnerConfiguration":
      var config: [String: String] = [:]
      for key in ["TestUserID", "PlatformPatchURL", "PrivacyUrl",
                  "FacebookAppID", "FacebookClientToken"] {
        config[key] = Bundle.main.object(forInfoDictionaryKey: key) as? String
      }
      config["cachedWebAddress"] = UserDefaults.standard.string(forKey: cachedAddressKey)
      let enableLog = Bundle.main.object(forInfoDictionaryKey: "EnableDebugLog") as? Bool ?? false
      config["EnableDebugLog"] = String(enableLog)
      result(config)

    case "getDeviceInfo":
      let zone = TimeZone.autoupdatingCurrent
      let minutes = zone.secondsFromGMT() / 60
      let offset = String(format: "UTC%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
      let language = Locale.preferredLanguages.first ?? "zh-CN"
      result(["language": language, "region": Locale(identifier: language).regionCode ?? Locale.current.regionCode ?? "CN",
              "timezone": zone.identifier.isEmpty || zone.identifier == "Local" ? offset : zone.identifier,
              "offsetMinutes": String(minutes)])

    case "saveWebAddress":
      if let url = WebViewController.webURL(from: call.arguments) {
        UserDefaults.standard.set(url.absoluteString, forKey: cachedAddressKey)
      }
      result(nil)

    case "presentWebPage":
      guard let url = WebViewController.webURL(from: arguments["url"]) else {
        result(nil)
        return
      }
      guard let settings = WebViewSettings(arguments["settings"]), let script = arguments["script"] as? String else {
        result(FlutterError(code: "invalid_settings", message: "Invalid WebView settings.", details: nil))
        return
      }
      guard let presenter = presenter, presenter.viewIfLoaded?.window != nil else {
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
      let browser = WebViewController(url: url, settings: settings, script: script) { [weak self] message, requestedURL in
        self?.hostChannel?.invokeMethod("webMessage", arguments: message) { response in
          guard let command = response as? [String: Any] else { return }
          self?.performNativeAction(command, requestedURL: requestedURL)
        }
      }
      presenter.present(browser, animated: true) { result(nil) }

    case "initializeFacebook":
      guard let appID = arguments["appId"] as? String, !appID.isEmpty,
            let token = arguments["clientToken"] as? String, !token.isEmpty else {
        result(FlutterError(code: "invalid_credentials", message: "Missing Facebook credentials.", details: nil))
        return
      }
      if !facebookInitialized {
        Settings.shared.appID = appID
        Settings.shared.clientToken = token
        _ = ApplicationDelegate.shared.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
        applyTrackingConsent(ATTrackingManager.trackingAuthorizationStatus)
        facebookInitialized = true
        AppEvents.shared.activateApp()
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func performNativeAction(_ args: [String: Any], requestedURL: URL?) {
    switch args["command"] as? String {
    case "openURL":
      guard let url = WebViewController.webURL(from: args["url"]), url == requestedURL else { return }
      UIApplication.shared.open(url)
    case "logEvent", "logPurchase":
      guard facebookInitialized, let name = args["name"] as? String, !name.isEmpty,
            let value = args["value"] as? NSNumber, value.doubleValue.isFinite,
            let currency = args["currency"] as? String else { return }
      if args["command"] as? String == "logPurchase" {
        guard !currency.isEmpty else { return }
        AppEvents.shared.logPurchase(amount: value.doubleValue, currency: currency)
      } else {
        let params: [AppEvents.ParameterName: Any] = currency.isEmpty ? [:] : [.currency: currency]
        AppEvents.shared.logEvent(AppEvents.Name(rawValue: name), valueToSum: value.doubleValue, parameters: params)
      }
    default:
      break
    }
  }

  @objc private func onActive() {
    if facebookInitialized { applyTrackingConsent(ATTrackingManager.trackingAuthorizationStatus) }
    resolveTrackingAuthorization()
  }

  private func resolveTrackingAuthorization() {
    guard !trackingWaiters.isEmpty, !requestingTracking else { return }
    let status = ATTrackingManager.trackingAuthorizationStatus
    guard status == .notDetermined else {
      finishTracking(status)
      return
    }
    guard UIApplication.shared.applicationState == .active else { return }
    requestingTracking = true
    ATTrackingManager.requestTrackingAuthorization { [weak self] status in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.requestingTracking = false
        if status == .notDetermined && UIApplication.shared.applicationState != .active { return }
        self.finishTracking(status)
      }
    }
  }

  private func finishTracking(_ status: ATTrackingManager.AuthorizationStatus) {
    let waiters = trackingWaiters
    trackingWaiters.removeAll()
    for complete in waiters { complete(Int(status.rawValue)) }
  }

  private func applyTrackingConsent(_ status: ATTrackingManager.AuthorizationStatus) {
    let authorized = status == .authorized
    Settings.shared.isAdvertiserIDCollectionEnabled = authorized
    if #unavailable(iOS 17.0) { Settings.shared.isAdvertiserTrackingEnabled = authorized }
  }
}

final class SceneDelegate: FlutterSceneDelegate {}
