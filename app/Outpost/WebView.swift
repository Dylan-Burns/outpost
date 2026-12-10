import SwiftUI
import WebKit

/// A web view for SwiftUI on iPhone, iPad and Mac.
struct WebView {
    let url: URL
    /// Loads the page again when this changes, even if `url` did not.
    var reloadKey: Int = 0
    let configuration: WKWebViewConfiguration
    /// Called with a link the page wants in a new window.
    var openWindow: ((URL) -> Void)?
    /// Called with a link that leaves Outpost.
    var openOutside: ((URL) -> Void)?
    var onCreate: ((WKWebView) -> Void)?

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebView
        var loaded: (URL, Int)?

        init(_ parent: WebView) { self.parent = parent }

        func load(_ view: WKWebView) {
            if let loaded, loaded.0 == parent.url, loaded.1 == parent.reloadKey { return }
            loaded = (parent.url, parent.reloadKey)
            view.load(URLRequest(url: parent.url))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" || url.host == "127.0.0.1" {
                return decisionHandler(.allow)
            }
            // Anything else leaves the app for the system's browser.
            parent.openOutside?(url)
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if url.host == "127.0.0.1" { parent.openWindow?(url) } else { parent.openOutside?(url) }
            }
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // The page's process was ended (memory): load it again.
            webView.reload()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    fileprivate func make(_ context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        #if DEBUG
        view.isInspectable = true
        #endif
        onCreate?(view)
        context.coordinator.load(view)
        return view
    }

    fileprivate func update(_ view: WKWebView, _ context: Context) {
        context.coordinator.parent = self
        context.coordinator.load(view)
    }
}

#if os(macOS)
extension WebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { make(context) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context) }
}
#else
extension WebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { make(context) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context) }
}
#endif
