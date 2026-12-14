import UIKit
import WebKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {

  private let settings: [String: Any] = [
    "fullScreen": true, "useSafeArea": true, "lightStatusBar": true,
    "backgroundRGB": 0, "controlsRGB": 0xFFFFFF,
    "javaScriptEnabled": true, "backForwardGestures": false,
    "closeButtonTitle": "", "retryButtonTitle": "Retry",
  ]

  @MainActor
  func testApplicationSceneHostsFlutter() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first { $0.delegate is SceneDelegate })
    let window = try XCTUnwrap((scene.delegate as? SceneDelegate)?.window)
    XCTAssertTrue(window.windowScene === scene)
    let root = try XCTUnwrap(window.rootViewController)
    XCTAssertTrue(root.isKind(of: try XCTUnwrap(NSClassFromString("FlutterViewController"))))
  }

  @MainActor
  func testPlatformWindowCoversHostAndReleasesOnlyItsOwnSession() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first { $0.delegate is SceneDelegate } as? UIWindowScene)
    let host = try XCTUnwrap((scene.delegate as? SceneDelegate)?.window)
    let originalRoot = try XCTUnwrap(host.rootViewController)
    let previousKeyWindow = scene.windows.first(where: { $0.isKeyWindow })
    let overlay = PlatformWebWindow()
    var closed: [String] = []
    overlay.onClosed = { closed.append($0) }
    defer {
      overlay.close(session: "test")
      previousKeyWindow?.makeKey()
    }
    var options = settings
    options["closeButtonTitle"] = "Close"
    let browser = WebViewController(url: try XCTUnwrap(URL(string: "about:blank")),
                                    settings: try XCTUnwrap(WebViewSettings(options)))
    XCTAssertTrue(overlay.show(browser, above: host, session: "test"))
    let window = try XCTUnwrap(overlay.window)
    XCTAssertTrue(window.windowScene === host.windowScene)
    XCTAssertTrue(window.rootViewController === browser)
    XCTAssertTrue(host.rootViewController === originalRoot)
    XCTAssertFalse(window.isHidden)
    XCTAssertGreaterThan(window.windowLevel.rawValue, host.windowLevel.rawValue)
    XCTAssertLessThan(window.windowLevel.rawValue, UIWindow.Level.alert.rawValue)
    overlay.close(session: "stale")
    XCTAssertTrue(overlay.window === window)
    let close = try XCTUnwrap(browser.view.subviews.compactMap { $0 as? UIButton }.first { $0.currentTitle == "Close" })
    close.sendActions(for: .touchUpInside)
    XCTAssertNil(overlay.window)
    XCTAssertNil(window.rootViewController)
    XCTAssertTrue(window.isHidden)
    XCTAssertTrue(host.rootViewController === originalRoot)
    XCTAssertEqual(closed, ["test"])
  }

  @MainActor
  func testHostBrowserHasNoPlatformScriptAndCanClose() throws {
    let browser = WebViewController(url: try XCTUnwrap(URL(string: "about:blank")),
                                    settings: WebViewSettings(hostCloseButton: true))
    browser.loadViewIfNeeded()
    let webView = try XCTUnwrap(browser.view.subviews.compactMap { $0 as? WKWebView }.first)
    XCTAssertTrue(webView.configuration.userContentController.userScripts.isEmpty)
    XCTAssertFalse(browser.isModalInPresentation)
    XCTAssertTrue(browser.view.subviews.compactMap { $0 as? UIButton }.contains { $0.currentTitle == "Close" })
  }

  @MainActor
  func testWebContentFitsTheSafeAreaAndCanRetryAFailedLoad() throws {
    let controller = WebViewController(url: try XCTUnwrap(URL(string: "about:blank")),
                                       settings: try XCTUnwrap(WebViewSettings(settings)))
    var logs: [String] = []
    controller.logNavigation = { logs.append($0) }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    controller.additionalSafeAreaInsets = UIEdgeInsets(top: 22, left: 0, bottom: 15, right: 0)
    controller.view.layoutIfNeeded()
    let webView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
    let retry = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UIButton }.first)

    XCTAssertEqual(controller.modalPresentationStyle, .fullScreen)
    if #available(iOS 13, *) { XCTAssertTrue(controller.isModalInPresentation) }
    XCTAssertEqual(controller.view.backgroundColor, UIColor(red: 0, green: 0, blue: 0, alpha: 1))
    XCTAssertEqual(retry.currentTitle, "Retry")
    XCTAssertEqual(controller.view.subviews.compactMap { $0 as? UIButton }.count, 1)
    XCTAssertEqual(webView.frame, controller.view.safeAreaLayoutGuide.layoutFrame)
    XCTAssertFalse(webView.isOpaque)
    XCTAssertTrue(retry.isHidden)
    controller.webView(webView, didFailProvisionalNavigation: nil, withError: URLError(.notConnectedToInternet))
    XCTAssertTrue(webView.isHidden)
    XCTAssertFalse(retry.isHidden)
    retry.sendActions(for: .touchUpInside)
    XCTAssertTrue(logs.contains { $0.contains("Navigation failed") && $0.contains("code=-1009") })
    XCTAssertEqual(Array(logs.suffix(2)), ["Showing retry button", "Retrying page load"])
    XCTAssertTrue(retry.isHidden)
    XCTAssertFalse(webView.isHidden)
  }

  @MainActor
  func testControllerAppliesDifferentPlatformSettings() throws {
    let alternate: [String: Any] = [
      "fullScreen": false, "useSafeArea": false, "lightStatusBar": false,
      "backgroundRGB": 0xFF0000, "controlsRGB": 0x00FF00,
      "backForwardGestures": true, "javaScriptEnabled": false,
      "closeButtonTitle": "Back", "retryButtonTitle": "Reload",
    ]
    let controller = WebViewController(url: try XCTUnwrap(URL(string: "about:blank")),
                                       settings: try XCTUnwrap(WebViewSettings(alternate)))
    controller.loadViewIfNeeded()
    controller.additionalSafeAreaInsets.top = 30
    controller.view.layoutIfNeeded()
    let webView = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
    XCTAssertEqual(controller.modalPresentationStyle, .pageSheet)
    XCTAssertEqual(webView.frame, controller.view.bounds)
    XCTAssertTrue(webView.allowsBackForwardNavigationGestures)
    if #available(iOS 14, *) {
      XCTAssertFalse(webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
    }
    if #available(iOS 13, *) {
      XCTAssertFalse(controller.isModalInPresentation)
      XCTAssertEqual(controller.preferredStatusBarStyle, .darkContent)
    }
    XCTAssertEqual(webView.backgroundColor, UIColor(red: 1, green: 0, blue: 0, alpha: 1))
    let buttons = controller.view.subviews.compactMap { $0 as? UIButton }
    XCTAssertEqual(Set(buttons.compactMap { $0.currentTitle }), Set(["Back", "Reload"]))
  }

  func testMalformedSettingsAreRejected() {
    var invalid = settings
    invalid.removeValue(forKey: "useSafeArea")
    XCTAssertNil(WebViewSettings(invalid))
    invalid = settings
    invalid["backgroundRGB"] = -1
    XCTAssertNil(WebViewSettings(invalid))
  }

  @MainActor
  func testTestUserIDAcceptsOnlyAbsoluteWebAddresses() {
    for address in ["https://example.com/test?q=1#section", "http://localhost:8080/test"] {
      XCTAssertEqual(WebViewController.webURL(from: "  \(address)\n")?.absoluteString, address)
    }
    let invalid: [Any?] = [nil, 123, "", "test-user-42", "//example.com", "https://",
                           "https://bad host", "https://example.com:99999",
                           "file:///tmp/test", "javascript:alert(1)"]
    for value in invalid {
      XCTAssertNil(WebViewController.webURL(from: value))
    }
  }

  @MainActor
  func testWebEventsRequireTheOriginalMainFrameOrigin() throws {
    let bridge = WebEventBridge(origin: try XCTUnwrap(URL(string: "https://example.test/app"))) { _, _ in }
    XCTAssertTrue(bridge.accepts(mainFrame: true, scheme: "https", host: "example.test", port: 0))
    XCTAssertTrue(bridge.accepts(mainFrame: true, scheme: "https", host: "example.test", port: 443))
    XCTAssertFalse(bridge.accepts(mainFrame: false, scheme: "https", host: "example.test", port: 443))
    XCTAssertFalse(bridge.accepts(mainFrame: true, scheme: "http", host: "example.test", port: 80))
    XCTAssertFalse(bridge.accepts(mainFrame: true, scheme: "https", host: "sub.example.test", port: 443))
    XCTAssertFalse(bridge.accepts(mainFrame: true, scheme: "https", host: "example.test", port: 8443))
  }
}
