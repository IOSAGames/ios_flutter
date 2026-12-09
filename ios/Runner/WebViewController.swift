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

final class WebViewController: UIViewController, WKNavigationDelegate {
  private let settings: WebViewSettings
  private var retryURL: URL
  private let webView: WKWebView
  private let retryButton = UIButton(type: .system)

  init(url: URL, settings: WebViewSettings) {
    self.settings = settings
    retryURL = url
    let configuration = WKWebViewConfiguration()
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

    let safe = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      webView.topAnchor.constraint(equalTo: settings.useSafeArea ? safe.topAnchor : view.topAnchor),
      webView.bottomAnchor.constraint(equalTo: settings.useSafeArea ? safe.bottomAnchor : view.bottomAnchor),
      webView.leadingAnchor.constraint(equalTo: settings.useSafeArea ? safe.leadingAnchor : view.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: settings.useSafeArea ? safe.trailingAnchor : view.trailingAnchor),
      retryButton.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      retryButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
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

  @objc private func closePage() { dismiss(animated: true) }

  @objc private func loadPage() {
    retryButton.isHidden = true
    webView.isHidden = false
    webView.load(URLRequest(url: retryURL))
  }

  private func showRetry(at url: URL?) {
    guard !settings.retryButtonTitle.isEmpty else { return }
    if let url = url, url.scheme?.lowercased() == "https" { retryURL = url }
    webView.isHidden = true
    retryButton.isHidden = false
  }

  private func showRetry(for error: Error) {
    let failure = error as NSError
    if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
    showRetry(at: failure.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if !settings.retryButtonTitle.isEmpty, navigationResponse.isForMainFrame,
       let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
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
    showRetry(at: webView.url)
  }
}
