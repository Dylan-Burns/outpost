import SwiftUI
import WebKit

/// The dashboard, served by the node inside the app.
struct DashboardView: View {
    @Environment(NodeController.self) private var node
    @Environment(\.openURL) private var openURL
    @State private var configuration: WKWebViewConfiguration?

    var body: some View {
        Group {
            if let url = node.dashboardURL, let configuration {
                WebView(url: url, reloadKey: node.generation, configuration: configuration,
                        openWindow: { openURL($0) }, openOutside: { openURL($0) })
                    .ignoresSafeArea(.container, edges: .bottom)
            } else if let failure = node.failure {
                ContentUnavailableView("Outpost could not start", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else {
                ProgressView("Starting Outpost…")
            }
        }
        .task(id: node.generation) {
            guard node.dashboardURL != nil else { return }
            let config = configuration ?? Self.makeConfiguration()
            await node.giveOwnerPass(to: config.websiteDataStore)
            configuration = config
        }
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
