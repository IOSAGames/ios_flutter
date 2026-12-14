import AppTrackingTransparency
import FacebookCore
import Flutter
import UIKit

enum PlatformLog {
  static let enabled = Bundle.main.object(forInfoDictionaryKey: "EnableDebugLog") as? Bool ?? false
  private static let start = ProcessInfo.processInfo.systemUptime

  static func write(_ message: String) {
    guard enabled else { return }
    let origin = start
    let elapsed = Int((ProcessInfo.processInfo.systemUptime - origin) * 1000)
    NSLog("[platform] [ios +%ldms] %@", elapsed, message)
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  private var facebookInitialized = false
  private var trackingWaiters: [FlutterResult] = []
  private var requestingTracking = false
  private var hostChannel: FlutterMethodChannel?
  private let platformWindow = PlatformWebWindow()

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
    platformWindow.onClosed = { [weak self] session in
      self?.hostChannel?.invokeMethod("platformWebPageClosed", arguments: session)
    }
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
      PlatformLog.write("[startup] Reading Runner configuration")
      result(runnerConfiguration())

    case "dismissPlatformWebPage":
      if let session = arguments["session"] as? String { platformWindow.close(session: session) }
      result(nil)

    case "presentHostWebPage", "presentWebPage":
      guard let url = WebViewController.webURL(from: arguments["url"]) else {
        result(FlutterError(code: "invalid_url", message: "Expected a web URL.", details: nil))
        return
      }
      guard let presenter = presenter, let host = hostWindow(for: presenter) else {
        result(FlutterError(code: "host_unavailable", message: "No active window.", details: nil))
        return
      }
      if call.method == "presentHostWebPage" {
        guard presenter.presentedViewController == nil else {
          result(FlutterError(code: "host_busy", message: "Another presentation is active.", details: nil))
          return
        }
        let settings = WebViewSettings(hostCloseButton: arguments["showCloseButton"] as? Bool ?? true)
        // The host browser never receives the platform script or event bridge.
        let browser = WebViewController(url: url, settings: settings)
        presenter.present(browser, animated: true) { result(nil) }
        return
      }
      guard let settings = WebViewSettings(arguments["settings"]),
            let script = arguments["script"] as? String,
            let session = arguments["session"] as? String, !session.isEmpty else {
        result(FlutterError(code: "invalid_settings", message: "Invalid WebView settings.", details: nil))
        return
      }
      if platformWindow.session == session {
        PlatformLog.write("[webview] Platform window already visible")
        result(nil)
        return
      }
      let browser = WebViewController(url: url, settings: settings, script: script) { [weak self] message, requestedURL in
        guard self?.platformWindow.session == session else { return }
        self?.hostChannel?.invokeMethod("webMessage", arguments: message) { response in
          guard self?.platformWindow.session == session, let command = response as? [String: Any] else { return }
          self?.performNativeAction(command, requestedURL: requestedURL)
        }
      }
      guard platformWindow.show(browser, above: host, session: session) else {
        PlatformLog.write("[webview] Cannot create platform window")
        result(FlutterError(code: "host_busy", message: "Cannot show platform window.", details: nil))
        return
      }
      PlatformLog.write("[webview] Platform window visible above host")
      result(nil)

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
        PlatformLog.write("[facebook] SDK configured and app activated")
      } else {
        PlatformLog.write("[facebook] SDK already configured")
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // A full-screen host modal can detach the Flutter view from its window.
  private func hostWindow(for presenter: UIViewController) -> UIWindow? {
    var current: UIViewController? = presenter
    while let controller = current {
      if let window = controller.viewIfLoaded?.window { return window }
      current = controller.presentedViewController
    }
    return nil
  }

  private func runnerConfiguration() -> [String: String] {
    let zone = TimeZone.autoupdatingCurrent
    let language = Locale.preferredLanguages.first ?? Locale.current.identifier
    var config = [
      "language": language,
      "region": Locale(identifier: language).regionCode ?? Locale.current.regionCode ?? "",
      "timezone": zone.identifier,
      "offsetMinutes": String(zone.secondsFromGMT() / 60),
      "EnableDebugLog": String(PlatformLog.enabled),
    ]
    for key in ["PlatformPatchURL", "TestUserID", "PrivacyUrl", "FacebookAppID", "FacebookClientToken"] {
      config[key] = Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
    // A module can import values written by older versions of Runner.
    if let identifier = Bundle.main.bundleIdentifier,
       let legacy = UserDefaults.standard.persistentDomain(forName: identifier) {
      for (key, value) in legacy where key.hasPrefix("platform.") {
        config[key] = value as? String
      }
    }
    do {
      config["moduleDataDirectory"] = try moduleDataDirectory().path
      PlatformLog.write("[cache] Module directory ready")
    } catch {
      PlatformLog.write("[cache] Cannot prepare module directory (code=\((error as NSError).code))")
    }
    return config
  }

  private func moduleDataDirectory() throws -> URL {
    let manager = FileManager.default
    let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)
    let directory = support.appendingPathComponent("PlatformModuleData", isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func performNativeAction(_ args: [String: Any], requestedURL: URL?) {
    switch args["command"] as? String {
    case "openURL":
      guard let url = WebViewController.webURL(from: args["url"]), url == requestedURL else {
        PlatformLog.write("[bridge] Rejected invalid or mismatched openURL")
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in
        PlatformLog.write("[bridge] External URL opened=\(opened)")
      }
    case "logEvent", "logPurchase":
      guard facebookInitialized else {
        PlatformLog.write("[facebook] Ignored event. SDK unavailable")
        return
      }
      guard let name = args["name"] as? String, !name.isEmpty,
            let value = args["value"] as? NSNumber, value.doubleValue.isFinite,
            let currency = args["currency"] as? String else {
        PlatformLog.write("[facebook] Ignored invalid event fields")
        return
      }
      if args["command"] as? String == "logPurchase" {
        guard !currency.isEmpty else {
          PlatformLog.write("[facebook] Ignored purchase without currency")
          return
        }
        AppEvents.shared.logPurchase(amount: value.doubleValue, currency: currency)
        PlatformLog.write("[facebook] Purchase forwarded to SDK")
      } else {
        let params: [AppEvents.ParameterName: Any] = currency.isEmpty ? [:] : [.currency: currency]
        AppEvents.shared.logEvent(AppEvents.Name(rawValue: name), valueToSum: value.doubleValue, parameters: params)
        PlatformLog.write("[facebook] Event forwarded to SDK")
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
      PlatformLog.write("[att] Using existing authorization decision")
      finishTracking(status)
      return
    }
    guard UIApplication.shared.applicationState == .active else {
      PlatformLog.write("[att] Waiting for active application")
      return
    }
    requestingTracking = true
    PlatformLog.write("[att] Requesting system authorization")
    ATTrackingManager.requestTrackingAuthorization { [weak self] status in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.requestingTracking = false
        if status == .notDetermined && UIApplication.shared.applicationState != .active {
          PlatformLog.write("[att] Request interrupted. Waiting for application to resume")
          return
        }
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
