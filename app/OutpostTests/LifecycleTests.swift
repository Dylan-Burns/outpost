import XCTest
import WebKit
@testable import Outpost

@MainActor
final class LifecycleTests: XCTestCase {
    /// Leaving the screen and coming straight back, faster than the node can
    /// close and reopen its sockets, ends with the dashboard answering.
    func testQuickBackgroundAndReturn() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        // A suspend that is slow to get going, as when iOS freezes the app
        // before it runs: the resume after it must still come last.
        node.pauseBefore = { name in
            if name == "suspend" { try? await Task.sleep(nanoseconds: 300_000_000) }
        }
        for round in 0..<3 {
            let a = Task { await node.suspend() }
            let b = Task { await node.resume() }
            _ = await (a.value, b.value)
            let api = try NodeAPI(node)
            let (code, _) = try await api.request("GET", "/api/status")
            XCTAssertEqual(code, 200, "round \(round): the dashboard does not answer after returning")
        }
    }

    /// Leaving the screen while the node is still starting: it is suspended
    /// as soon as it has started (iOS would take its sockets), and coming
    /// back finds it answering.
    func testBackgroundWhileStarting() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        defer { node.stop() }
        let starting = Task { await node.start() }
        await Task.yield()
        await node.suspend()
        await starting.value
        let api = try NodeAPI(node)
        let asleep = try? await api.request("GET", "/api/status")
        XCTAssertNotEqual(asleep?.0, 200, "the node was left listening in the background")
        await node.resume()
        let (code, _) = try await NodeAPI(node).request("GET", "/api/status")
        XCTAssertEqual(code, 200, "the dashboard does not answer after returning")
    }

    /// The dashboard asked for while the node is not listening (its page's
    /// process was ended while the app was away) loads once it is.
    func testTheDashboardLoadsOnceTheNodeListens() async throws {
        let port = freePort()
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        let coordinator = WebView(url: url, configuration: WKWebViewConfiguration(), router: LinkRouter(dashboard: url, library: nil)).makeCoordinator()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        view.navigationDelegate = coordinator
        coordinator.load(view)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let server = try ChunkServer(routes: ["/": ("text/html", ["<p>dashboard</p>"], 0)], port: port)
        _ = try await server.start()
        defer { server.stop() }
        try await waitUntil("the dashboard to load", timeout: 15) {
            (try? await view.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String) == "dashboard"
        }
        withExtendedLifetime(coordinator) {} // the web view holds its delegate weakly
    }

    /// A reader window remembers the page, not the address: the ports change
    /// every time the app starts.
    func testReaderPageSurvivesNewPorts() throws {
        let page = ReaderPage(url: URL(string: "http://127.0.0.1:50002/content/water/A/Boiling?x=1#top")!)
        let saved = try JSONEncoder().encode(page)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("50002"), "the port was saved")
        let restored = try JSONDecoder().decode(ReaderPage.self, from: saved)
        XCTAssertEqual(restored.url(on: URL(string: "http://127.0.0.1:61234")!)?.absoluteString,
                       "http://127.0.0.1:61234/content/water/A/Boiling?x=1#top")
    }

    /// A reader opened before the node is up (a Mac restoring its windows at
    /// launch) gets its pass once the node is up, not an empty one.
    func testReaderBeforeTheNodeStarts() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        let early = await node.readerConfiguration()
        XCTAssertNil(early, "a reader was given a configuration with no pass")
        await node.start()
        defer { node.stop() }
        let config = await node.readerConfiguration()
        let cookies = await config?.websiteDataStore.httpCookieStore.allCookies() ?? []
        XCTAssertEqual(cookies.first { $0.name == "outpost_reader" }?.value, node.readerToken)
    }

    #if os(macOS)
    /// Quitting the Mac app stops the node cleanly.
    func testQuittingStopsTheNode() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        XCTAssertNotNil(node.dashboardURL)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        XCTAssertNil(node.dashboardURL, "the node is still running after the app quit")
    }
    #endif
}
