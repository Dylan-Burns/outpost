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
        // The pages ask the app for what only it can do.
        XCTAssertEqual(router.route(URL(string: "outpost-app:add-zim")!), .app("add-zim"))
    }

    /// Inside the reader, archive pages stay in the reader, and a link back
    /// to the dashboard's address does not open with the reader's pass.
    func testInsideTheReader() {
        let router = LinkRouter(dashboard: dashboard, library: library, inReader: true)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50002/content/water/A/Fire")!), .stay)
        XCTAssertEqual(router.route(URL(string: "http://127.0.0.1:50001/api/system")!), .blocked)
    }

    /// Subframes of a page may only be pages of the same kind.
    func testSubframes() {
        let dash = LinkRouter(dashboard: dashboard, library: library)
        XCTAssertFalse(dash.allowsSubframe(URL(string: "http://127.0.0.1:50002/content/x")!), "an archive page inside the dashboard")
        XCTAssertTrue(dash.allowsSubframe(URL(string: "http://127.0.0.1:50001/maps")!))
        let reader = LinkRouter(dashboard: dashboard, library: library, inReader: true)
        XCTAssertTrue(reader.allowsSubframe(URL(string: "http://127.0.0.1:50002/content/x/frame")!))
        XCTAssertFalse(reader.allowsSubframe(URL(string: "http://127.0.0.1:50001/")!), "the dashboard inside an archive page")
    }

    /// The reader's web view holds the reader's pass and never the owner's:
    /// with it, the library opens and the dashboard's API does not.
    func testReaderPassOpensOnlyTheLibrary() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let config = ReaderView.makeConfiguration()
        await node.giveReaderPass(to: config.websiteDataStore)
        let cookies = await config.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertEqual(cookies.map(\.name), ["outpost_reader"])
        let pass = try XCTUnwrap(cookies.first?.value)

        func status(_ base: URL?, _ path: String) async throws -> Int {
            var req = URLRequest(url: try XCTUnwrap(URL(string: path, relativeTo: base)))
            req.httpShouldHandleCookies = false
            req.setValue("outpost_reader=\(pass)", forHTTPHeaderField: "Cookie")
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        try await waitUntil("the library to start") { try await status(node.libraryURL, "/") == 200 }
        for path in ["/api/system", "/api/library", "/api/catalog", "/api/jobs"] {
            let code = try await status(node.dashboardURL, path)
            XCTAssertEqual(code, 401, "\(path) with the reader's pass")
        }
    }
}
