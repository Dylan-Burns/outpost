import SwiftUI

#if os(iOS)
/// iOS starts the app in the background when downloads it handed to the
/// system finish while it was closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundTransfers.shared.finishedEvents = completionHandler
    }
}
#endif

@main
struct OutpostApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var node = NodeController()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environment(node)
                // A ZIM file opened from Files, another app, or the Finder.
                .onOpenURL { url in Task { await node.open(url) } }
                .task {
                    // As the host of the unit tests the app starts no node of
                    // its own: each test starts the one it needs.
                    if !Device.underTest {
                        await node.start()
                        await node.keepAwakeWhileBusy()
                    }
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
