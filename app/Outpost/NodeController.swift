import Foundation
import Observation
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
    /// Changes each time the addresses move, so web views can follow.
    private(set) var generation = 0

    @ObservationIgnored let dataDir: URL
    @ObservationIgnored let host: HostBridge
    @ObservationIgnored private(set) var node: MobileNode?
    @ObservationIgnored private var starting = false

    init(dataDir: URL = NodeController.defaultDataDir, host: HostBridge = HostBridge()) {
        self.dataDir = dataDir
        self.host = host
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
        cfg.site = ProcessInfo.processInfo.environment["OUTPOST_SITE"] ?? ""
        cfg.deviceName = Device.name
        cfg.deviceKind = Device.kind
        cfg.memBytes = MemoryBudget.allowance()
        cfg.hasLLM = HostBridge.canRunModels
        cfg.llmName = HostBridge.modelRunnerName
        let host = self.host
        let dir = dataDir
        let result: Result<MobileNode, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
            readURLs()
        case .failure(let error):
            failure = error.localizedDescription
        }
    }

    /// The app is leaving the screen: iOS will take its listening sockets.
    func suspend() async {
        guard let node else { return }
        await Task.detached { node.suspend() }.value
    }

    /// The app is back: listen again, perhaps at new addresses.
    func resume() async {
        guard let node else { return }
        let error: Error? = await Task.detached {
            do { try node.resume(); return nil } catch { return error }
        }.value
        if let error { failure = error.localizedDescription }
        readURLs()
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
