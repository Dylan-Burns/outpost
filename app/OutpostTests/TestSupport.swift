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
func waitUntil(_ what: String, timeout: TimeInterval = 15, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while try await !condition() {
        if Date() > deadline { XCTFail("timed out waiting for \(what)"); return }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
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
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            done = c
            webView.load(URLRequest(url: url))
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
        try await webView.callAsyncJavaScript(body, contentWorld: .page)
    }
}

/// A tiny HTTP server on 127.0.0.1 for tests: each path answers with a list
/// of chunks, sent `gap` seconds apart.
final class ChunkServer {
    let listener: NWListener
    private let routes: [String: (type: String, chunks: [String], gap: TimeInterval)]
    private let queue = DispatchQueue(label: "chunk-server")

    init(routes: [String: (type: String, chunks: [String], gap: TimeInterval)]) throws {
        self.routes = routes
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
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
