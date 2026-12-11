import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A page of the library, opened from the dashboard. It keeps the page's
/// path, not its address: the library's port changes each time the app
/// starts, and a Mac restores reader windows from one launch to the next.
struct ReaderPage: Identifiable, Hashable, Codable {
    let path: String
    var id: String { path }

    init(url: URL) {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: true)
        c?.scheme = nil
        c?.host = nil
        c?.port = nil
        path = c?.string ?? url.path
    }

    /// The page at the library's address now.
    func url(on library: URL) -> URL? {
        URL(string: path, relativeTo: library)?.absoluteURL
    }
}

/// The reader: archive pages in a web view of their own, holding only the
/// reader's pass, with back, forward, find, share and close.
struct ReaderView: View {
    let page: ReaderPage
    /// Closes the reader when it is a column beside the dashboard.
    var onClose: (() -> Void)?
    @Environment(NodeController.self) private var node
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var configuration: WKWebViewConfiguration?
    @State private var webView: WKWebView?
    @State private var title = ""
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var finding = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if finding {
                    FindBar(actions: webView.map { PageActions(webView: $0, home: nil) }, shown: $finding)
                    Divider()
                }
                if let configuration, let library = node.libraryURL, let url = page.url(on: library) {
                    WebView(url: url, configuration: configuration,
                            router: LinkRouter(dashboard: node.dashboardURL, library: node.libraryURL, inReader: true),
                            openOutside: { openURL($0) },
                            onCreate: { webView = $0 })
                        .ignoresSafeArea(.container, edges: .bottom)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .focusedSceneValue(\.pageActions, webView.map { PageActions(webView: $0, home: nil) })
            .focusedSceneValue(\.showFind, $finding)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar }
        }
        // Again whenever the node starts or moves: a reader restored at launch
        // waits for it, and gets the pass of the node now running.
        .task(id: node.generation) {
            if let config = await node.readerConfiguration() { configuration = config }
        }
        .task(id: webView.map(ObjectIdentifier.init)) {
            // Follow the page's title and history while the reader is open.
            guard let webView else { return }
            while !Task.isCancelled {
                title = webView.title ?? ""
                canGoBack = webView.canGoBack
                canGoForward = webView.canGoForward
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { webView?.goBack() } label: { Label("Back", systemImage: "chevron.backward") }
                .disabled(!canGoBack)
            Button { webView?.goForward() } label: { Label("Forward", systemImage: "chevron.forward") }
                .disabled(!canGoForward)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { finding.toggle() } label: { Label("Find on Page", systemImage: "magnifyingglass") }
            if let webView {
                ShareLink(item: PagePDF(webView: webView, title: title),
                          preview: SharePreview(title.isEmpty ? "Outpost page" : title)) {
                    Label("Share as PDF", systemImage: "square.and.arrow.up")
                }
            }
            if let onClose {
                Button { onClose() } label: { Label("Close", systemImage: "xmark") }
            } else {
                #if os(iOS)
                Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                #endif
            }
        }
    }

    /// The reader's cookies and storage are its own, apart from the
    /// dashboard's.
    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5B1E7D03-2C1A-4E59-8F0B-7A4D52E9C202")!)
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []
        #endif
        return config
    }
}

/// The page as a PDF, made when it is shared: the page's own address only
/// works on this device.
struct PagePDF: Transferable {
    let webView: WKWebView
    let title: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { page in
            try await page.webView.pdf()
        }
        .suggestedFileName { $0.title.isEmpty ? "Outpost page.pdf" : "\($0.title).pdf" }
    }
}
