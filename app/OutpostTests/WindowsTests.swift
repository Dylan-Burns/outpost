import SwiftUI
import WebKit
import XCTest
@testable import Outpost

@MainActor
final class WindowsTests: XCTestCase {
    /// Where a page of the library opens: a window of its own on a Mac, a
    /// column beside the dashboard on an iPad with room, a sheet otherwise.
    func testWhereTheReaderOpens() {
        XCTAssertEqual(ReaderPlacement.choose(mac: true, horizontal: .regular), .window)
        XCTAssertEqual(ReaderPlacement.choose(mac: false, horizontal: .regular), .column)
        XCTAssertEqual(ReaderPlacement.choose(mac: false, horizontal: .compact), .sheet)
        XCTAssertEqual(ReaderPlacement.choose(mac: false, horizontal: nil), .sheet)
    }

    /// Back, forward, reload and find act on the page.
    func testPageActions() async throws {
        let server = try ChunkServer(routes: [
            "/one": ("text/html", ["<title>One</title><p>Boil water for one minute.</p><a id=next href=/two>next</a>"], 0),
            "/two": ("text/html", ["<title>Two</title><p>Second page</p>"], 0),
        ])
        let port = try await server.start()
        defer { server.stop() }
        let page = PageLoader()
        try await page.load(URL(string: "http://127.0.0.1:\(port)/one")!)
        try await page.load(URL(string: "http://127.0.0.1:\(port)/two")!)
        let actions = PageActions(webView: page.webView, home: nil)
        XCTAssertTrue(actions.canGoBack)
        actions.back()
        try await waitUntil("going back") { page.webView.title == "One" }
        let found = await actions.find("water", backwards: false)
        XCTAssertTrue(found)
        let missing = await actions.find("tourniquet", backwards: false)
        XCTAssertFalse(missing)
        actions.forward()
        try await waitUntil("going forward") { page.webView.title == "Two" }
    }
}
