import WebKit
import XCTest
@testable import Outpost

@MainActor
final class ReaderTests: XCTestCase {
    let dashboard = URL(string: "http://127.0.0.1:50001/")!
    let library = URL(string: "http://127.0.0.1:50002/")!

    /// Where each link goes: archive pages to the reader, the dashboard's
    /// own pages stay, anything else leaves for the system's browser.
    func testLinksGoWhereTheyShould() {
        let router = LinkRouter(dashboard: dashboard, library: library)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50002/content/water/A/Boiling")!), .reader)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50001/#/search")!), .stay)
        XCTAssertEqual(router.route(URL(string: "https://en.wikipedia.org/wiki/Water")!), .outside)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:9/elsewhere")!), .blocked)
        XCTAssertEqual(router.route(URL(string: "mailto:someone@example.org")!), .outside)
        XCTAssertEqual(router.route(URL(string: "about:blank")!), .stay)
        XCTAssertEqual(router.route(URL(string: "javascript:alert(1)")!), .blocked)
        XCTAssertEqual(router.route(URL(string: "file:///etc/passwd")!), .blocked)
    }

    /// Inside the reader, archive pages stay in the reader, and a link back
    /// to the dashboard's address does not open with the reader's pass.
    func testInsideTheReader() {
        let router = LinkRouter(dashboard: dashboard, library: library, inReader: true)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50002/content/water/A/Fire")!), .stay)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50001/api/system")!), .blocked)
    }

    /// The reader's web view holds the reader's pass and never the owner's,
    /// so a script inside an archive page cannot act as the owner.
    func testReaderCannotReachTheDashboardAPI() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let config = ReaderView.makeConfiguration()
        await node.giveReaderPass(to: config.websiteDataStore)
        let cookies = await config.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertEqual(cookies.map(\.name), ["outpost_reader"])

        let page = PageLoader(store: config.websiteDataStore)
        try await page.load(try XCTUnwrap(node.libraryURL))
        let api = try XCTUnwrap(URL(string: "/api/system", relativeTo: node.dashboardURL)).absoluteString
        let outcome = try await page.run("""
            try {
              const r = await fetch('\(api)', {credentials: 'include'});
              return 'status ' + r.status;
            } catch (e) { return 'blocked'; }
            """) as? String
        XCTAssertTrue(outcome == "blocked" || outcome == "status 401", outcome ?? "nil")
    }
}
