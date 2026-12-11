import XCTest
@testable import Outpost

/// A debug build can open the dashboard at a page other than Home
/// (OUTPOST_START_PATH, for screenshots); only a dashboard path is accepted.
final class StartPageTests: XCTestCase {
    private let home = URL(string: "http://127.0.0.1:50123/")!

    func testAPathOpensThatPage() {
        XCTAssertEqual(StartPage.url(home, path: "/maps").absoluteString, "http://127.0.0.1:50123/maps")
        XCTAssertEqual(StartPage.url(home, path: "/library").absoluteString, "http://127.0.0.1:50123/library")
        XCTAssertEqual(StartPage.url(home, path: "/search?q=clean+water").absoluteString, "http://127.0.0.1:50123/search?q=clean+water")
    }

    func testAnythingElseOpensHome() {
        for bad in [nil, "", "maps", "//evil.example/", "http://evil.example/", "/maps?x=1", "/../x", "/search?q=a&x=1", "/search?q=<b>", "/search?q="] {
            XCTAssertEqual(StartPage.url(home, path: bad), home, "\(bad ?? "nil")")
        }
    }
}
