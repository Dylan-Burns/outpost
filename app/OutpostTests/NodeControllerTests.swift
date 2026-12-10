import WebKit
import XCTest
@testable import Outpost

@MainActor
final class NodeControllerTests: XCTestCase {
    /// The node starts inside the app and its dashboard loads in a web view
    /// that carries the owner's cookie.
    func testDashboardLoads() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let url = try XCTUnwrap(node.dashboardURL, "the node did not start: \(node.failure ?? "")")
        XCTAssertEqual(url.host, "127.0.0.1")

        let page = PageLoader()
        await node.giveOwnerPass(to: page.webView.configuration.websiteDataStore)
        try await page.load(url)
        try await waitUntil("the dashboard to draw") {
            (try await page.run("return document.querySelector('main') !== null") as? Bool) == true
        }
        let status = try await page.run("const r = await fetch('/api/status'); const j = await r.json(); return [j.embedded, j.signedIn]") as? [Bool]
        XCTAssertEqual(status, [true, true], "the page is not the owner's")
    }

    /// A web view on a loopback address receives a streamed answer as it is
    /// written, not all at once at the end: the assistant depends on it.
    func testStreamingArrivesInPieces() async throws {
        let page = """
        <!doctype html><meta charset=utf-8><body><script>
        window.times = [];
        (async () => {
          const r = await fetch('/stream');
          const reader = r.body.getReader();
          for (;;) { const { done } = await reader.read(); if (done) break; window.times.push(Date.now()); }
          window.finished = true;
        })();
        </script>
        """
        let server = try ChunkServer(routes: [
            "/": ("text/html; charset=utf-8", [page], 0),
            "/stream": ("text/plain; charset=utf-8", ["one ", "two ", "three ", "four ", "five"], 1.0),
        ])
        let port = try await server.start()
        defer { server.stop() }
        let loader = PageLoader()
        try await loader.load(URL(string: "http://127.0.0.1:\(port)/")!)
        try await waitUntil("the stream to finish", timeout: 20) {
            (try await loader.run("return window.finished === true") as? Bool) == true
        }
        let result = try await loader.run("return window.times")
        let times = try XCTUnwrap(result as? [Double])
        XCTAssertGreaterThanOrEqual(times.count, 2, "the answer arrived in one piece")
        XCTAssertGreaterThan(times.last! - times.first!, 2000, "the pieces arrived together, not as they were written")
    }
}
