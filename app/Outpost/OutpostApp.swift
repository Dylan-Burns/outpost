import SwiftUI

@main
struct OutpostApp: App {
    @State private var node = NodeController()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environment(node)
                .task {
                    // As the host of the unit tests the app starts no node of
                    // its own: each test starts the one it needs.
                    if !Device.underTest { await node.start() }
                }
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    node.freeMemory()
                }
                // iOS takes the listening sockets of an app in the background:
                // the node lets go of them, and listens again on return.
                .onChange(of: phase) { _, phase in
                    switch phase {
                    case .background: Task { await node.suspend() }
                    case .active: Task { await node.resume() }
                    default: break
                    }
                }
                #endif
        }
        #if os(macOS)
        WindowGroup("Library", for: ReaderPage.self) { $page in
            if let page {
                ReaderView(page: page).environment(node)
            }
        }
        #endif
    }
}
