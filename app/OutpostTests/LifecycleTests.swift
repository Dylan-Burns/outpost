import XCTest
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
