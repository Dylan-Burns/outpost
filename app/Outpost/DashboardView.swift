import SwiftUI
import WebKit

/// The dashboard, served by the node inside the app.
struct DashboardView: View {
    @Environment(NodeController.self) private var node
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontal
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var configuration: WKWebViewConfiguration?
    @State private var reading: ReaderPage?
    @State private var choosingZIM = false
    @State private var webView: WKWebView?
    @State private var finding = false
    @State private var showingLicences = false
    @State private var showingNotice = FirstRunNotice.shouldShow() && !Device.underTest

    private var placement: ReaderPlacement {
        #if os(macOS)
        return ReaderPlacement.choose(mac: true, horizontal: horizontal)
        #else
        return ReaderPlacement.choose(mac: false, horizontal: horizontal)
        #endif
    }

    var body: some View {
        @Bindable var node = node
        GeometryReader { geo in
            HStack(spacing: 0) {
                dashboard
                if placement == .column, let page = reading {
                    Divider()
                    ReaderView(page: page, onClose: { reading = nil })
                        .id(page)
                        .frame(width: max(360, geo.size.width * 0.45))
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .animation(.default, value: reading)
        .sheet(isPresented: $showingLicences) { LicencesView() }
        .sheet(isPresented: $showingNotice) { FirstRunNotice { showingNotice = false } }
        .fileImporter(isPresented: $choosingZIM, allowedContentTypes: [.zim], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { for url in urls { await node.open(url) } }
            }
        }
        .onChange(of: node.wantsZIM) { _, wants in
            if wants { choosingZIM = true; node.wantsZIM = false }
        }
        .alert(node.notice ?? "", isPresented: Binding(get: { node.notice != nil }, set: { if !$0 { node.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        #if os(iOS)
        .sheet(item: Binding(get: { placement == .sheet ? reading : nil }, set: { reading = $0 })) { page in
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

    @ViewBuilder private var dashboard: some View {
        Group {
            if let url = node.dashboardURL, let configuration {
                VStack(spacing: 0) {
                    if finding {
                        FindBar(actions: webView.map { PageActions(webView: $0, home: url) }, shown: $finding)
                        Divider()
                    }
                    WebView(url: StartPage.url(url), reloadKey: node.generation, configuration: configuration,
                            router: LinkRouter(dashboard: node.dashboardURL, library: node.libraryURL),
                            openWindow: { read($0) }, openOutside: { openURL($0) },
                            appAction: { act($0) },
                            onCreate: { webView = $0 })
                        // The dashboard pads itself for the status bar and
                        // the home indicator (viewport-fit=cover).
                        .ignoresSafeArea()
                }
                .overlay(alignment: .top) {
                    if let failure = node.failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .padding()
                    }
                }
                .focusedSceneValue(\.pageActions, webView.map { PageActions(webView: $0, home: url) })
                .focusedSceneValue(\.showFind, $finding)
            } else if let failure = node.failure {
                ContentUnavailableView("Outpost could not start", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else {
                ProgressView("Starting Outpost…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    /// Something a page asked the app to do.
    private func act(_ action: String) {
        switch action {
        case "add-zim":
            choosingZIM = true
        case "licences":
            showingLicences = true
        case "show-data":
            #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([node.dataDir])
            #endif
        default:
            break
        }
    }

    /// Opens a page of the library in the reader: a window of its own on a
    /// Mac, a column beside the dashboard on an iPad with room, a sheet
    /// otherwise.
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
