import UIKit
import WebKit

struct WebViewSettings: Decodable {
  let fullScreen: Bool
  let useSafeArea: Bool
  let backgroundRGB: Int
  let controlsRGB: Int
  let lightStatusBar: Bool
  let javaScriptEnabled: Bool
  let backForwardGestures: Bool
  let closeButtonTitle: String
  let retryButtonTitle: String

  init(hostCloseButton: Bool) {
    fullScreen = true
    useSafeArea = true
    backgroundRGB = 0x000000
    controlsRGB = 0xFFFFFF
    lightStatusBar = true
    javaScriptEnabled = true
    backForwardGestures = true
    closeButtonTitle = hostCloseButton ? "Close" : ""
    retryButtonTitle = "Retry"
  }

  init?(_ arguments: Any?) {
    guard let values = arguments as? [String: Any],
          JSONSerialization.isValidJSONObject(values),
          let data = try? JSONSerialization.data(withJSONObject: values),
          let settings = try? JSONDecoder().decode(Self.self, from: data),
          (0...0xFFFFFF).contains(settings.backgroundRGB),
          (0...0xFFFFFF).contains(settings.controlsRGB) else { return nil }
    self = settings
  }
}

private extension UIColor {
  convenience init(rgb: Int) {
    self.init(red: CGFloat((rgb >> 16) & 255) / 255,
              green: CGFloat((rgb >> 8) & 255) / 255,
              blue: CGFloat(rgb & 255) / 255, alpha: 1)
  }
}

@MainActor
final class WebEventBridge: NSObject, WKScriptMessageHandler {
  private let origin: URL
  private let send: ([String: Any], URL?) -> Void

  init(origin: URL, send: @escaping ([String: Any], URL?) -> Void) {
    self.origin = origin
    self.send = send
  }

  func accepts(mainFrame: Bool, scheme: String, host: String, port: Int) -> Bool {
    let defaultPort = origin.scheme?.lowercased() == "https" ? 443 : 80
    return mainFrame && scheme.lowercased() == origin.scheme?.lowercased()
      && host.lowercased() == origin.host?.lowercased()
      && (port == 0 ? defaultPort : port) == (origin.port ?? defaultPort)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    let source = message.frameInfo.securityOrigin
    guard accepts(mainFrame: message.frameInfo.isMainFrame, scheme: source.protocol, host: source.host, port: source.port) else {
      PlatformLog.write("[bridge] Rejected message from untrusted frame or origin")
      return
    }
    guard let envelope = message.body as? [String: Any], let body = envelope["body"] as? [String: Any],
          JSONSerialization.isValidJSONObject(body) else {
      PlatformLog.write("[bridge] Rejected malformed message envelope")
      return
    }
    PlatformLog.write("[bridge] Passing web message to platform")
    send(body, WebViewController.webURL(from: envelope["requestedURL"]))
  }
}

/// Keep platform content above ordinary app presentations without replacing
/// the Flutter root or raising the window to a system alert level.
@MainActor
final class PlatformWebWindow {
  private(set) var window: UIWindow?
  private(set) var session: String?
  private weak var host: UIWindow?
  var onClosed: ((String) -> Void)?

  func show(_ browser: WebViewController, above host: UIWindow, session: String) -> Bool {
    guard window == nil, let scene = host.windowScene else { return false }
    let overlay = UIWindow(windowScene: scene)
    overlay.windowLevel = UIWindow.Level(rawValue: host.windowLevel.rawValue + 1)
    self.host = host
    self.window = overlay
    self.session = session
    browser.onClose = { [weak self] in self?.close(session: session) }
    if PlatformLog.enabled {
      browser.logNavigation = { PlatformLog.write("[webview] \($0)") }
    }
    if browser.modalPresentationStyle == .fullScreen {
      overlay.rootViewController = browser
      overlay.makeKeyAndVisible()
    } else {
      let container = UIViewController()
      overlay.rootViewController = container
      overlay.makeKeyAndVisible()
      container.present(browser, animated: false)
      browser.presentationController?.delegate = browser
    }
    return true
  }

  func close(session: String) {
    guard session == self.session, let overlay = window else { return }
    let restoreHost = overlay.isKeyWindow
    self.session = nil
    window = nil
    overlay.isHidden = true
    overlay.rootViewController = nil
    if restoreHost, let host = host, !host.isHidden { host.makeKey() }
    self.host = nil
    PlatformLog.write("[webview] Platform window closed")
    onClosed?(session)
  }
}

final class WebViewController: UIViewController, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
  static func webURL(from value: Any?) -> URL? {
    guard let string = value as? String else { return nil }
    let address = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          let components = URLComponents(string: address),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host, !host.isEmpty,
          host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          (0...65535).contains(components.port ?? 0) else { return nil }
    return components.url
  }

  private let settings: WebViewSettings
  private var retryURL: URL
  private let webView: WKWebView
  private let retryButton = UIButton(type: .system)
  private let loading = UIActivityIndicatorView(style: .large)
  var onClose: (() -> Void)?
  var logNavigation: ((String) -> Void)?

  init(url: URL, settings: WebViewSettings, script: String = "", onEvent: @escaping ([String: Any], URL?) -> Void = { _, _ in }) {
    self.settings = settings
    retryURL = url
    let configuration = WKWebViewConfiguration()
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    if settings.javaScriptEnabled && !script.isEmpty {
      configuration.userContentController.add(WebEventBridge(origin: url, send: onEvent), name: "iosapp")
      configuration.userContentController.addUserScript(WKUserScript(source: script,
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    if #available(iOS 14, *) {
      configuration.defaultWebpagePreferences.allowsContentJavaScript = settings.javaScriptEnabled
    } else {
      configuration.preferences.javaScriptEnabled = settings.javaScriptEnabled
    }
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = settings.fullScreen ? .fullScreen : .pageSheet
    if #available(iOS 13, *) { isModalInPresentation = settings.closeButtonTitle.isEmpty }
  }

  required init?(coder: NSCoder) { fatalError("Use init(url:settings:)") }

  override var preferredStatusBarStyle: UIStatusBarStyle {
    if settings.lightStatusBar { return .lightContent }
    if #available(iOS 13, *) { return .darkContent }
    return .default
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    let background = UIColor(rgb: settings.backgroundRGB)
    let foreground = UIColor(rgb: settings.controlsRGB)
    view.backgroundColor = background
    webView.allowsBackForwardNavigationGestures = settings.backForwardGestures
    webView.navigationDelegate = self
    webView.isOpaque = false
    webView.backgroundColor = background
    webView.scrollView.backgroundColor = background
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    if #available(iOS 15, *) { webView.underPageBackgroundColor = background }
    webView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(webView)

    retryButton.setTitle(settings.retryButtonTitle, for: .normal)
    retryButton.setTitleColor(foreground, for: .normal)
    retryButton.addTarget(self, action: #selector(loadPage), for: .touchUpInside)
    retryButton.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(retryButton)
    loading.color = foreground
    loading.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(loading)

    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      webView.topAnchor.constraint(equalTo: settings.useSafeArea ? safe.topAnchor : view.topAnchor),
      webView.bottomAnchor.constraint(equalTo: settings.useSafeArea ? safe.bottomAnchor : view.bottomAnchor),
      webView.leadingAnchor.constraint(equalTo: settings.useSafeArea ? safe.leadingAnchor : view.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: settings.useSafeArea ? safe.trailingAnchor : view.trailingAnchor),
      retryButton.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      retryButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
      loading.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      loading.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
      retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      retryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
    ])
    if !settings.closeButtonTitle.isEmpty {
      let close = UIButton(type: .system)
      close.setTitle(settings.closeButtonTitle, for: .normal)
      close.setTitleColor(foreground, for: .normal)
      close.backgroundColor = background
      close.addTarget(self, action: #selector(closePage), for: .touchUpInside)
      close.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(close)
      NSLayoutConstraint.activate([
        close.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
        close.topAnchor.constraint(equalTo: safe.topAnchor),
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }
    loadPage()
  }

  @objc private func closePage() {
    if presentingViewController != nil {
      dismiss(animated: true, completion: onClose)
    } else {
      onClose?()
    }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    onClose?()
  }

  @objc private func loadPage() {
    if !retryButton.isHidden { logNavigation?("Retrying page load") }
    retryButton.isHidden = true
    webView.isHidden = false
    webView.load(URLRequest(url: retryURL))
  }

  private func showRetry(at url: URL?) {
    loading.stopAnimating()
    guard !settings.retryButtonTitle.isEmpty else { return }
    if let url = Self.webURL(from: url?.absoluteString) { retryURL = url }
    webView.isHidden = true
    retryButton.isHidden = false
    logNavigation?("Showing retry button")
  }

  private func showRetry(for error: Error) {
    let failure = error as NSError
    if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
    logNavigation?("Navigation failed (\(failure.domain), code=\(failure.code))")
    showRetry(at: failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    logNavigation?("Navigation started")
    loading.startAnimating()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    logNavigation?("Navigation finished")
    loading.stopAnimating()
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    guard navigationResponse.isForMainFrame,
          let response = navigationResponse.response as? HTTPURLResponse else {
      decisionHandler(.allow)
      return
    }
    logNavigation?("Main frame HTTP \(response.statusCode)")
    if !settings.retryButtonTitle.isEmpty, response.statusCode >= 400 {
      showRetry(at: response.url)
      decisionHandler(.cancel)
    } else {
      decisionHandler(.allow)
    }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    showRetry(for: error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    showRetry(for: error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    logNavigation?("Web content process terminated")
    showRetry(at: webView.url)
  }
}
