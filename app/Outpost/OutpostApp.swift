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
#else
/// On a Mac, closing the last window quits Outpost, which stops the node.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
#endif

@main
struct OutpostApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @State private var node = NodeController()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        mainWindow
        #if os(macOS)
        readerWindows
        #endif
    }

    private var mainWindow: some Scene {
        WindowGroup {
            DashboardView()
                .environment(node)
                // Outpost is black and white; its chrome is dark to match.
                .preferredColorScheme(.dark)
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
                    case .background:
                        // Ask iOS for the moments it takes to close the
                        // sockets and free the model, so the app is not
                        // frozen half-way with the model still in memory.
                        var id = UIBackgroundTaskIdentifier.invalid
                        id = UIApplication.shared.beginBackgroundTask(withName: "Outpost lets go") {
                            UIApplication.shared.endBackgroundTask(id)
                        }
                        Task {
                            await node.suspend()
                            UIApplication.shared.endBackgroundTask(id)
                        }
                    case .active: Task { await node.resume() }
                    default: break
                    }
                }
                #else
                .frame(minWidth: 900, minHeight: 600)
                #endif
        }
        .commands { OutpostCommands(node: node) }
        #if os(macOS)
        .defaultSize(width: 1240, height: 860)
        #endif
    }

    #if os(macOS)
    /// On a Mac, each page of the library opens in a window of its own.
    private var readerWindows: some Scene {
        WindowGroup("Library", for: ReaderPage.self) { $page in
            if let page {
                ReaderView(page: page).environment(node)
                    .frame(minWidth: 520, minHeight: 480)
            }
        }
        .defaultSize(width: 900, height: 820)
        .commands { OutpostCommands(node: node) }
    }
    #endif
}
