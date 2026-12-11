import XCTest
@testable import Outpost

final class KiwixBridgeTests: XCTestCase {
    private var bridge: KiwixBridge!

    override func setUp() { bridge = KiwixBridge() }
    override func tearDown() { bridge.stop(); bridge = nil }

    /// The archive is copied first: the library opens files by path, and a
    /// test must not depend on where the bundle keeps its resources.
    private func smallZim() throws -> String {
        let dir = temporaryFolder(self)
        let dest = dir.appendingPathComponent("small.zim")
        try FileManager.default.copyItem(at: try fixture("small", "zim"), to: dest)
        return dest.path
    }

    func testServesAnArticle() async throws {
        let failed = bridge.setBooks([try smallZim()])
        XCTAssertEqual(failed, [])
        XCTAssertEqual(bridge.bookCount, 1)
        let port = freePort()
        try bridge.start(onPort: port)
        let (code, body) = try await fetch("http://127.0.0.1:\(port)/content/small/Water")
        XCTAssertEqual(code, 200)
        XCTAssertTrue(body.contains("Boil water"), body)
    }

    func testSearchFindsIt() async throws {
        _ = bridge.setBooks([try smallZim()])
        let port = freePort()
        try bridge.start(onPort: port)
        let (code, body) = try await fetch("http://127.0.0.1:\(port)/search?pattern=chlorine&books.name=small&format=xml&start=0&pageLength=10")
        XCTAssertEqual(code, 200)
        XCTAssertTrue(body.contains("/content/small/Water"), body)
    }

    /// A file that is not an archive is named and skipped (Review focus 5).
    func testRefusesABrokenFile() throws {
        let bad = temporaryFolder(self).appendingPathComponent("x.zim")
        try Data(repeating: 7, count: 100).write(to: bad)
        let good = try smallZim()
        let failed = bridge.setBooks([bad.path, good])
        XCTAssertEqual(failed, ["x.zim"])
        XCTAssertEqual(bridge.bookCount, 1)
    }

    /// Setting the books again takes away those no longer listed.
    func testSetBooksReplacesTheLibrary() async throws {
        let path = try smallZim()
        _ = bridge.setBooks([path])
        let port = freePort()
        try bridge.start(onPort: port)
        _ = bridge.setBooks([])
        XCTAssertEqual(bridge.bookCount, 0)
        let (code, _) = try await fetch("http://127.0.0.1:\(port)/content/small/Water")
        XCTAssertEqual(code, 404)
    }

    func testStopFreesThePort() throws {
        let port = freePort()
        try bridge.start(onPort: port)
        XCTAssertFalse(portIsFree(port))
        bridge.stop()
        XCTAssertTrue(portIsFree(port))
        // And it can start again.
        try bridge.start(onPort: port)
    }

    /// A path that cannot be a file name is named and skipped, not a crash.
    func testAPathThatCannotBeAFileName() throws {
        let failed = bridge.setBooks(["/tmp/a\u{0}b.zim", try smallZim()])
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(bridge.bookCount, 1)
    }

    /// Catalog archives are dated (wikipedia_en_x_2026-12.zim) and the
    /// Library page links to each by its name without the date, as
    /// kiwix-serve --nodatealiases serves them on a computer.
    func testDatedArchivesAnswerToTheirUndatedName() async throws {
        let dated = temporaryFolder(self).appendingPathComponent("small_2026-12.zim")
        try FileManager.default.copyItem(at: try fixture("small", "zim"), to: dated)
        XCTAssertEqual(bridge.setBooks([dated.path]), [])
        let port = freePort()
        try bridge.start(onPort: port)
        let (code, body) = try await fetch("http://127.0.0.1:\(port)/content/small/Water")
        XCTAssertEqual(code, 200)
        XCTAssertTrue(body.contains("Boil water"), body)
    }

    /// Under a secret root, the engine's port gives nothing to anyone who
    /// does not know it (Review focus 4).
    func testServesOnlyUnderTheRoot() async throws {
        _ = bridge.setBooks([try smallZim()])
        let port = freePort()
        try bridge.start(onPort: port, root: "/ksecret123")
        let (outside, _) = try await fetch("http://127.0.0.1:\(port)/content/small/Water")
        XCTAssertEqual(outside, 404)
        let (inside, body) = try await fetch("http://127.0.0.1:\(port)/ksecret123/content/small/Water")
        XCTAssertEqual(inside, 200)
        XCTAssertTrue(body.contains("Boil water"))
    }
}
