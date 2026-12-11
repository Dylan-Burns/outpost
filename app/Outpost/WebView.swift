import SwiftUI
import WebKit

/// A web view for SwiftUI on iPhone, iPad and Mac.
struct WebView {
    let url: URL
    /// Loads the page again when this changes, even if `url` did not.
    var reloadKey: Int = 0
    let configuration: WKWebViewConfiguration
    /// Decides where each link goes.
    var router = LinkRouter()
    /// Called with a link that belongs in the reader.
    var openWindow: ((URL) -> Void)?
    /// Called with a link that leaves Outpost.
    var openOutside: ((URL) -> Void)?
    /// Called when a page asks the app to do something (outpost-app:...).
    var appAction: ((String) -> Void)?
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
            // Subframes (an archive page's own frames) follow their page.
            if action.targetFrame?.isMainFrame == false {
                return decisionHandler(parent.router.allowsSubframe(url) ? .allow : .cancel)
            }
            switch parent.router.route(url) {
            case .stay: decisionHandler(.allow)
            case .reader: parent.openWindow?(url); decisionHandler(.cancel)
            case .outside: parent.openOutside?(url); decisionHandler(.cancel)
            case .blocked: decisionHandler(.cancel)
            case .app(let action): parent.appAction?(action); decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = action.request.url else { return nil }
            switch parent.router.route(url) {
            case .stay: webView.load(action.request)
            case .reader: parent.openWindow?(url)
            case .outside: parent.openOutside?(url)
            case .blocked: break
            case .app(let action): parent.appAction?(action)
            }
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // The page's process was ended (memory): load it again. If the
            // node is not listening yet (the app is away, or just back), the
            // load fails and is tried again below.
            if webView.url == nil { webView.load(URLRequest(url: parent.url)) } else { webView.reload() }
        }

        private var retries = 0

        func webView(_ webView: WKWebView, didFinish _: WKNavigation!) { retries = 0 }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
            // Outpost's own page, and nothing listening there yet: the node
            // is suspended or starting. Try again, more slowly each time.
            let e = error as NSError
            let unreachable = [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut]
            guard e.domain == NSURLErrorDomain, unreachable.contains(e.code) else { return }
            let failing = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? parent.url
            guard failing.host == parent.url.host else { return }
            retries += 1
            let delay = min(0.5 * Double(retries), 3)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                guard let self, let webView, webView.url == nil || webView.url?.host == self.parent.url.host else { return }
                // The node may be back on another port: then the dashboard's own.
                let url = failing.port == self.parent.url.port ? failing : self.parent.url
                webView.load(URLRequest(url: url))
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    fileprivate func make(_ context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        // Black behind the page until it draws, not a white flash: the
        // dashboard is dark. Archive pages paint their own background.
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        #else
        view.underPageBackgroundColor = .black
        #endif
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
