import Foundation
import Observation
#if os(iOS)
import UIKit
#endif
import OutpostCore
import WebKit

/// Runs the node inside the app: starts it, tells it when the app leaves the
/// screen and comes back, and gives the web views their passes.
@Observable
@MainActor
final class NodeController {
    private(set) var dashboardURL: URL?
    private(set) var libraryURL: URL?
    private(set) var failure: String?
    /// A short message for the person: what happened to a file they opened.
    var notice: String?
    /// The menu asked for a ZIM file to be chosen (iPad with a keyboard).
    var wantsZIM = false
    /// Changes each time the addresses move, so web views can follow.
    private(set) var generation = 0

    @ObservationIgnored let dataDir: URL
    @ObservationIgnored let host: HostBridge
    @ObservationIgnored private(set) var node: MobileNode?
    @ObservationIgnored private var starting = false
    /// The app left the screen while the node was starting.
    @ObservationIgnored private var suspendWhenStarted = false
    /// The last suspend or resume: each waits for the one before, so a quick
    /// trip to the background and back always ends listening.
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    /// Files opened before the node was up (a cold launch from Files).
    @ObservationIgnored private var waitingToOpen: [URL] = []
    /// For tests: a pause before each suspend ("suspend") or resume
    /// ("resume"), to make a slow transition happen on purpose.
    @ObservationIgnored var pauseBefore: (@Sendable (String) async -> Void)?

    /// The Outpost website, or a test fixture's address.
    @ObservationIgnored let site: String
    /// A test catalog's key (end-to-end tests); used only in debug builds.
    @ObservationIgnored let testKey: String

    init(dataDir: URL = NodeController.defaultDataDir, host: HostBridge = HostBridge(), site: String? = nil, testKey: String? = nil) {
        self.dataDir = dataDir
        self.host = host
        self.site = site ?? ProcessInfo.processInfo.environment["OUTPOST_SITE"] ?? ""
        self.testKey = testKey ?? ""
        #if os(macOS)
        // Quitting the Mac app stops the node cleanly: downloads keep their
        // place and the library closes its archives.
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        #endif
    }

    /// Application Support/Outpost: kept, not purged, and (Storage.prepare)
    /// left out of backups, since all of it can be downloaded again.
    nonisolated static var defaultDataDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Outpost", isDirectory: true)
    }

    var ownerToken: String { node?.ownerToken() ?? "" }
    var readerToken: String { node?.readerToken() ?? "" }

    /// Starts the node, off the main thread.
    func start() async {
        guard node == nil, !starting else { return }
        starting = true
        defer { starting = false }
        let cfg = MobileConfig()
        cfg.dataDir = dataDir.path
        cfg.version = Device.version
        cfg.site = site
        #if DEBUG
        cfg.testKey = testKey // a release build never trusts another catalog key
        #endif
        cfg.deviceName = Device.name
        cfg.deviceKind = Device.kind
        cfg.memBytes = MemoryBudget.allowance()
        cfg.hasLLM = HostBridge.canRunModels
        cfg.llmName = HostBridge.modelRunnerName
        let host = self.host
        let dir = dataDir
        let result: Result<MobileNode, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try Storage.prepare(dir)
                var error: NSError?
                guard let node = MobileStart(cfg, host, &error) else {
                    throw error ?? HostError.failed("Outpost could not start.")
                }
                return .success(node)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let node):
            self.node = node
            failure = nil
            if suspendWhenStarted {
                // The app left the screen while the node started.
                suspendWhenStarted = false
                await suspend()
            }
            readURLs()
            let early = waitingToOpen
            waitingToOpen = []
            for url in early { await open(url) }
        case .failure(let error):
            failure = error.localizedDescription
        }
    }

    /// The app is leaving the screen: iOS will take its listening sockets.
    func suspend() async {
        // Still starting: it suspends as soon as it has started.
        if node == nil && starting { suspendWhenStarted = true }
        await inOrder("suspend") { node in node.suspend(); return nil }
    }

    /// The app is back: listen again, perhaps at new addresses.
    func resume() async {
        suspendWhenStarted = false
        let error = await inOrder("resume") { node in
            do { try node.resume(); return nil } catch { return error }
        }
        failure = error?.localizedDescription
        readURLs()
    }

    /// Runs a suspend or resume off the main thread, after the one before.
    private func inOrder(_ name: String, _ op: @escaping @Sendable (MobileNode) -> Error?) async -> Error? {
        guard let node else { return nil }
        let previous = transition
        let pause = pauseBefore
        var result: Error?
        let task = Task { @MainActor in
            await previous?.value
            result = await Task.detached {
                await pause?(name)
                return op(node)
            }.value
        }
        transition = task
        await task.value
        return result
    }

    /// Adds a ZIM file the person opened (from Files, the Finder, or the
    /// app's own "Add a ZIM file") to the library.
    func open(_ url: URL) async {
        guard let node else {
            waitingToOpen.append(url) // added once the node is up
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        let error: Error? = await Task.detached {
            do { try node.importZIM(url.path); return nil } catch { return error }
        }.value
        if scoped { url.stopAccessingSecurityScopedResource() }
        // A file another app handed over may have been copied into our own
        // Inbox; that copy is ours to remove. Nothing else is touched.
        if url.deletingLastPathComponent().standardizedFileURL == Self.inbox.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let error {
            notice = "“\(url.lastPathComponent)” could not be added: \(Self.sentence(error.localizedDescription))"
        } else {
            notice = "Added “\(name)” to the library."
        }
    }

    /// Where iOS puts copies of files other apps hand to this one.
    private static var inbox: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox", isDirectory: true)
    }

    private static func sentence(_ s: String) -> String {
        s.hasSuffix(".") ? s : s + "."
    }

    /// While downloads run and the app is open, the screen stays on: map
    /// regions are cut only while Outpost runs, and a phone that locks
    /// stops it. Runs until the task is cancelled.
    func keepAwakeWhileBusy() async {
        #if os(macOS)
        var activity: NSObjectProtocol?
        #endif
        while !Task.isCancelled {
            let busy = await Task.detached { [node] in node?.busy() ?? false }.value
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = busy
            #else
            if busy, activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Outpost is downloading")
            } else if !busy, let a = activity {
                ProcessInfo.processInfo.endActivity(a)
                activity = nil
            }
            #endif
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    /// The system is short of memory: stop any answer and free the model.
    func freeMemory() {
        host.interruptModel()
        guard let node else { return }
        Task.detached { node.freeMemory() }
    }

    func stop() {
        node?.stop()
        node = nil
        dashboardURL = nil
        libraryURL = nil
    }

    private func readURLs() {
        guard let node else { return }
        let dash = URL(string: node.dashboardURL())
        let lib = URL(string: node.libraryURL())
        if dash != dashboardURL || lib != libraryURL {
            dashboardURL = dash
            libraryURL = lib
            generation += 1
        }
    }

    /// Puts the owner's pass in a web view's cookie store.
    func giveOwnerPass(to store: WKWebsiteDataStore) async {
        await setCookie(name: "outpost_owner", value: ownerToken, in: store)
    }

    /// A web view configuration for the reader, holding the reader's pass;
    /// nil until the node is up and has made one.
    func readerConfiguration() async -> WKWebViewConfiguration? {
        guard !readerToken.isEmpty else { return nil }
        let config = ReaderView.makeConfiguration()
        await giveReaderPass(to: config.websiteDataStore)
        return config
    }

    /// Puts the reader's pass in a web view's cookie store.
    func giveReaderPass(to store: WKWebsiteDataStore) async {
        await setCookie(name: "outpost_reader", value: readerToken, in: store)
    }

    private func setCookie(name: String, value: String, in store: WKWebsiteDataStore) async {
        guard !value.isEmpty, let cookie = HTTPCookie(properties: [
            .name: name, .value: value, .domain: "127.0.0.1", .path: "/",
            HTTPCookiePropertyKey("HttpOnly"): "TRUE", .sameSitePolicy: HTTPCookieStringPolicy.sameSiteStrict,
        ]) else { return }
        await store.httpCookieStore.setCookie(cookie)
    }
}
