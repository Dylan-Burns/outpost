import SwiftUI
import WebKit

/// The dashboard, served by the node inside the app.
struct DashboardView: View {
    @Environment(NodeController.self) private var node
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var configuration: WKWebViewConfiguration?
    @State private var reading: ReaderPage?
    @State private var choosingZIM = false

    var body: some View {
        Group {
            if let url = node.dashboardURL, let configuration {
                WebView(url: url, reloadKey: node.generation, configuration: configuration,
                        router: LinkRouter(dashboard: node.dashboardURL, library: node.libraryURL),
                        openWindow: { read($0) }, openOutside: { openURL($0) },
                        appAction: { if $0 == "add-zim" { choosingZIM = true } })
                    .ignoresSafeArea(.container, edges: .bottom)
                    .overlay(alignment: .top) {
                        if let failure = node.failure {
                            Label(failure, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .padding()
                        }
                    }
            } else if let failure = node.failure {
                ContentUnavailableView("Outpost could not start", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else {
                ProgressView("Starting Outpost…")
            }
        }
        .fileImporter(isPresented: $choosingZIM, allowedContentTypes: [.zim]) { result in
            if case .success(let url) = result { Task { await node.open(url) } }
        }
        .alert(node.notice ?? "", isPresented: Binding(get: { node.notice != nil }, set: { if !$0 { node.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        #if os(iOS)
        .sheet(item: $reading) { page in
            ReaderView(page: page).environment(node)
        }
        #endif
        .task(id: node.generation) {
            guard node.dashboardURL != nil else { return }
            let config = configuration ?? Self.makeConfiguration()
            await node.giveOwnerPass(to: config.websiteDataStore)
            configuration = config
        }
    }

    /// Opens a page of the library in the reader: a sheet on iPhone and
    /// iPad, a window of its own on a Mac.
    private func read(_ url: URL) {
        #if os(macOS)
        openWindow(value: ReaderPage(url: url))
        #else
        reading = ReaderPage(url: url)
        #endif
    }

    /// The dashboard keeps its own cookies and storage, apart from the
    /// reader's: archive pages never see the owner's pass.
    static func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "0D7A5B2C-6B57-4C0E-9C1F-0A57D45B0A01")!)
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []
        #endif
        return config
    }
}
