import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// What can be done to the page in front: the menus and keyboard shortcuts
/// act on whichever web view has focus, the dashboard's or a reader's.
@MainActor
struct PageActions {
    let webView: WKWebView
    /// Where Home goes; nil for a reader.
    let home: URL?

    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }

    func back() { webView.goBack() }
    func forward() { webView.goForward() }
    func reload() { webView.reload() }
    func goHome() { if let home { webView.load(URLRequest(url: home)) } }

    /// Finds the next (or previous) place `text` appears on the page and
    /// shows it; false when it does not appear.
    func find(_ text: String, backwards: Bool) async -> Bool {
        guard !text.isEmpty else { return false }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        config.caseSensitive = false
        return (try? await webView.find(text, configuration: config).matchFound) ?? false
    }
}

struct PageActionsKey: FocusedValueKey {
    typealias Value = PageActions
}

struct FindKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var pageActions: PageActions? {
        get { self[PageActionsKey.self] }
        set { self[PageActionsKey.self] = newValue }
    }

    /// Shows the find bar of the window in front.
    var showFind: Binding<Bool>? {
        get { self[FindKey.self] }
        set { self[FindKey.self] = newValue }
    }
}

/// The menus: Open ZIM File, Find, and a Go menu.
struct OutpostCommands: Commands {
    let node: NodeController
    @FocusedValue(\.pageActions) private var page
    @FocusedValue(\.showFind) private var showFind

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open ZIM File…") { openZIM() }
                .keyboardShortcut("o")
        }
        CommandGroup(after: .textEditing) {
            Button("Find on Page…") { showFind?.wrappedValue = true }
                .keyboardShortcut("f")
                .disabled(showFind == nil)
        }
        CommandMenu("Go") {
            Button("Back") { page?.back() }
                .keyboardShortcut("[")
                .disabled(page?.canGoBack != true)
            Button("Forward") { page?.forward() }
                .keyboardShortcut("]")
                .disabled(page?.canGoForward != true)
            Divider()
            Button("Reload Page") { page?.reload() }
                .keyboardShortcut("r")
                .disabled(page == nil)
            Button("Home") { page?.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(page?.home == nil)
        }
    }

    private func openZIM() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zim]
        panel.allowsMultipleSelection = true
        panel.message = "Choose ZIM archives to add to the library."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { @MainActor in
            for url in urls { await node.open(url) }
        }
        #else
        node.wantsZIM = true
        #endif
    }
}

/// Where a page of the library opens.
enum ReaderPlacement: Equatable {
    case window // a Mac: a window of its own
    case column // an iPad with room: beside the dashboard
    case sheet  // an iPhone, or an iPad in a narrow split

    static func choose(mac: Bool, horizontal: UserInterfaceSizeClass?) -> ReaderPlacement {
        if mac { return .window }
        return horizontal == .regular ? .column : .sheet
    }
}

/// A bar to find words on the page.
struct FindBar: View {
    let actions: PageActions?
    @Binding var shown: Bool
    @State private var text = ""
    @State private var missing = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find on page", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { Task { await go(backwards: false) } }
                .onChange(of: text) { _, _ in missing = false }
            if missing { Text("Not found").font(.callout).foregroundStyle(.secondary) }
            Button { Task { await go(backwards: true) } } label: { Image(systemName: "chevron.up") }
                .help("Previous")
            Button { Task { await go(backwards: false) } } label: { Image(systemName: "chevron.down") }
                .help("Next")
            Button("Done") { shown = false }
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .onAppear { focused = true }
    }

    private func go(backwards: Bool) async {
        guard let actions else { return }
        missing = !(await actions.find(text, backwards: backwards))
    }
}
