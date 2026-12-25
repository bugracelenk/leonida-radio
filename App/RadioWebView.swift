import SwiftUI
import UIKit
import WebKit

/// The radio's screen: the bundled `web` folder in one web view that behaves like an app, not like a web page.
struct RadioWebView: UIViewRepresentable {
    let bridge: RadioBridge

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let root = Bundle.main.bundleURL.appendingPathComponent("web", isDirectory: true)
        configuration.setURLSchemeHandler(PageSchemeHandler(root: root), forURLScheme: PageSchemeHandler.scheme)
        // the persistent store, for the page's localStorage
        configuration.websiteDataStore = .default()
        // no selection, no magnifier
        configuration.preferences.isTextInteractionEnabled = false
        bridge.install(in: configuration.userContentController)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.underPageBackgroundColor = .black
        webView.scrollView.backgroundColor = .black
        // the page fills the screen and scrolls only its own lists
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // the page's viewport forbids zoom too
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.load(URLRequest(url: PageSchemeHandler.startURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let ours = navigationAction.request.url.map(PageSchemeHandler.isAppOrigin) ?? false
            decisionHandler(ours && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            nil
        }

        // iPadOS may end the page's process to free memory; a blank screen would stay without this
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.load(URLRequest(url: PageSchemeHandler.startURL))
        }
    }
}
