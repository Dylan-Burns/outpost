import XCTest
@testable import Outpost

final class PDFBridgeTests: XCTestCase {
    func testReadsPages() throws {
        let data = try Data(contentsOf: try fixture("two-pages", "pdf"))
        let pages = try PDFBridge.pages(of: data)
        XCTAssertEqual(pages.count, 2)
        XCTAssertTrue(pages[0].contains("Boil water"), pages[0])
        XCTAssertTrue(pages[1].contains("tourniquet"), pages[1])
    }

    /// Bytes that are not a PDF are an error, not a crash (Review focus 5).
    func testGarbageIsAnError() {
        var garbage = Data("%PDF-1.7\n".utf8)
        garbage.append(Data((0..<5000).map { _ in UInt8.random(in: 0...255) }))
        XCTAssertThrowsError(try PDFBridge.pages(of: garbage))
        XCTAssertThrowsError(try PDFBridge.pages(of: Data()))
    }

    /// A document that takes too long is given up, so it cannot hold the node.
    func testGivesUpOnTime() throws {
        let data = try Data(contentsOf: try fixture("two-pages", "pdf"))
        let start = Date()
        XCTAssertThrowsError(try PDFBridge.pages(of: data, timeout: 0, maxPages: 2000)) { error in
            XCTAssertTrue("\(error.localizedDescription)".contains("too long"), error.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    /// The host hands the node a JSON list of page texts.
    func testHostAnswersInJSON() throws {
        let data = try Data(contentsOf: try fixture("two-pages", "pdf"))
        var error: NSError?
        let json = HostBridge().pdfPages(data, error: &error)
        XCTAssertNil(error)
        let pages = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String]
        XCTAssertEqual(pages?.count, 2)
    }
}
