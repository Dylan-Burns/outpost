import Foundation
import Network
import WebKit
import XCTest
@testable import Outpost

/// A temporary folder that is removed when the test ends.
func temporaryFolder(_ test: XCTestCase) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("outpost-test-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

/// Waits until `condition` holds, checking every 100 ms.
@MainActor
func waitUntil(_ what: String, timeout: TimeInterval = 15, _ condition: @escaping @MainActor () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while try await !within(60, what, { try await condition() }) {
        if Date() > deadline { XCTFail("timed out waiting for \(what)"); return }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
}

struct TimedOut: LocalizedError {
    let what: String
    var errorDescription: String? { "timed out: \(what)" }
}

/// Runs `body`, or fails after `seconds` even if `body` never returns (a web
/// view that stops answering, say), so a test fails instead of hanging.
@MainActor
func within<T>(_ seconds: TimeInterval, _ what: String, _ body: @escaping @MainActor () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
        var done = false
        Task { @MainActor in
            do {
                let value = try await body()
                if !done { done = true; c.resume(returning: value) }
            } catch {
                if !done { done = true; c.resume(throwing: error) }
            }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if !done { done = true; c.resume(throwing: TimedOut(what: what)) }
        }
    }
}

/// A line in the test log, to see where a long test is.
func step(_ text: String) {
    print("[outpost test] \(text)")
}

/// Loads a page in a web view and waits for it to finish loading.
@MainActor
final class PageLoader: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var done: CheckedContinuation<Void, Error>?

    init(store: WKWebsiteDataStore = .nonPersistent()) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        super.init()
        webView.navigationDelegate = self
    }

    func load(_ url: URL) async throws {
        try await within(30, "loading \(url.path)") {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.done = c
                self.webView.load(URLRequest(url: url))
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        done?.resume(); done = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        done?.resume(throwing: error); done = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        done?.resume(throwing: error); done = nil
    }

    /// Runs `body` as an async function in the page and returns its result.
    func run(_ body: String) async throws -> Any? {
        try await within(30, "running a script in the page") {
            try await self.webView.callAsyncJavaScript(body, contentWorld: .page)
        }
    }
}

/// A tiny HTTP server on 127.0.0.1 for tests: each path answers with a list
/// of chunks, sent `gap` seconds apart.
final class ChunkServer {
    let listener: NWListener
    private let routes: [String: (type: String, chunks: [String], gap: TimeInterval)]
    private let queue = DispatchQueue(label: "chunk-server")

    init(routes: [String: (type: String, chunks: [String], gap: TimeInterval)], port: Int? = nil) throws {
        self.routes = routes
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port.flatMap { NWEndpoint.Port(rawValue: UInt16($0)) } ?? .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
    }

    func start() async throws -> Int {
        let ready = AsyncStream<Int> { cont in
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let port = self?.listener.port?.rawValue { cont.yield(Int(port)); cont.finish() }
            }
        }
        listener.start(queue: queue)
        for await port in ready { return port }
        throw URLError(.cannotConnectToHost)
    }

    func stop() { listener.cancel() }

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            guard let route = self.routes[path] else {
                conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nTransfer-Encoding: chunked\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
            for (i, chunk) in route.chunks.enumerated() {
                self.queue.asyncAfter(deadline: .now() + route.gap * Double(i)) {
                    let bytes = Data(chunk.utf8)
                    var frame = Data((String(bytes.count, radix: 16) + "\r\n").utf8)
                    frame.append(bytes); frame.append(Data("\r\n".utf8))
                    if i == route.chunks.count - 1 { frame.append(Data("0\r\n\r\n".utf8)) }
                    conn.send(content: frame, completion: .contentProcessed { _ in
                        if i == route.chunks.count - 1 { conn.cancel() }
                    })
                }
            }
        }
    }
}

/// A loopback port nothing is listening on right now.
func freePort() -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
    _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    return Int(UInt16(bigEndian: addr.sin_port))
}

/// Whether a loopback port can be listened on.
func portIsFree(_ port: Int) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = UInt16(port).bigEndian
    let len = socklen_t(MemoryLayout<sockaddr_in>.size)
    return withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } } == 0
}

/// GETs a URL and returns its status and body.
func fetch(_ url: String) async throws -> (Int, String) {
    let (data, response) = try await URLSession.shared.data(from: URL(string: url)!)
    return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
}

/// A file from the test bundle's Fixtures folder.
func fixture(_ name: String, _ ext: String) throws -> URL {
    try XCTUnwrap(Bundle(for: NodeControllerTests.self).url(forResource: name, withExtension: ext), "no fixture \(name).\(ext)")
}

/// The node's API, called as the dashboard calls it: with the owner's pass,
/// from the dashboard's own origin, and the CSRF token for writes.
struct NodeAPI {
    let base: URL
    let owner: String

    @MainActor init(_ node: NodeController) throws {
        base = try XCTUnwrap(node.dashboardURL)
        owner = node.ownerToken
    }

    func request(_ method: String, _ path: String, body: Any? = nil) async throws -> (Int, Any?) {
        var req = URLRequest(url: URL(string: path, relativeTo: base)!)
        req.httpMethod = method
        req.httpShouldHandleCookies = false
        req.setValue("outpost_owner=\(owner)", forHTTPHeaderField: "Cookie")
        req.setValue(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), forHTTPHeaderField: "Origin")
        if let body {
            let status = try await get("/api/status") as? [String: Any]
            req.setValue(status?["csrf"] as? String ?? "", forHTTPHeaderField: "X-CSRF-Token")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (code, try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    func get(_ path: String) async throws -> Any? {
        let (code, json) = try await request("GET", path)
        guard code == 200 else { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "GET \(path): \(code) \(String(describing: json))"]) }
        return json
    }

    func post(_ path: String, _ body: Any) async throws -> (Int, Any?) {
        try await request("POST", path, body: body)
    }
}
