import XCTest
@testable import Outpost

final class BackgroundTransfersTests: XCTestCase {
    private var server: ChunkServer!
    private var port = 0

    override func setUp() async throws {
        server = try ChunkServer(routes: [
            "/quick": ("application/octet-stream", ["one ", "two ", "three"], 0),
            "/slow": ("application/octet-stream", ["a", "b", "c", "d"], 0.7),
            "/missing": ("text/plain", [], 0),
        ])
        port = try await server.start()
    }

    override func tearDown() { server.stop() }

    private func transfers() -> BackgroundTransfers {
        // A session of its own per test: background sessions outlive the
        // object that made them, and share their identifier's tasks.
        BackgroundTransfers(identifier: "org.projectoutpost.app.tests.\(UUID().uuidString)")
    }

    private func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    func testTransfersAFile() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("x.part").path
        var progress: [Int64] = []
        let lock = NSLock()
        try t.transfer(url: url("/quick"), to: part, size: 0) { done, _ in lock.lock(); progress.append(done); lock.unlock() }
        XCTAssertEqual(try String(contentsOfFile: part, encoding: .utf8), "one two three")
        lock.lock(); defer { lock.unlock() }
        XCTAssertFalse(progress.isEmpty, "no progress was reported")
    }

    /// Two asks for the same file share one transfer: a node that starts
    /// again asks again for a download the system is still doing.
    func testJoinsATransferUnderWay() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("slow.part").path
        let group = DispatchGroup()
        var errors: [Error?] = [nil, nil]
        for i in 0..<2 {
            group.enter()
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(i) * 0.4) {
                do { try t.transfer(url: self.url("/slow"), to: part, size: 0) { _, _ in } } catch { errors[i] = error }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)
        XCTAssertNil(errors[0]); XCTAssertNil(errors[1])
        XCTAssertEqual(try String(contentsOfFile: part, encoding: .utf8), "abcd")
        XCTAssertEqual(t.tasksStarted, 1, "the second ask started a second transfer")
    }

    func testCancel() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("slow.part").path
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { t.cancel(partPath: part) }
        let start = Date()
        XCTAssertThrowsError(try t.transfer(url: url("/slow"), to: part, size: 0) { _, _ in })
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part))
    }

    func testAServerErrorIsAnError() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("m.part").path
        XCTAssertThrowsError(try t.transfer(url: url("/nothing-here"), to: part, size: 0) { _, _ in }) { error in
            XCTAssertTrue(error.localizedDescription.contains("404"), error.localizedDescription)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: part))
    }

    /// A cancel that comes before the system has even been asked still stops
    /// the transfer.
    func testCancelAtOnce() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("slow.part").path
        DispatchQueue.global().async { t.cancel(partPath: part) }
        let start = Date()
        XCTAssertThrowsError(try t.transfer(url: url("/slow"), to: part, size: 0) { _, _ in })
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5)
    }

    /// Resume data kept for another address is not used for this one.
    func testResumeDataForAnotherAddressIsNotUsed() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("q.part").path
        try Data("not real resume data".utf8).write(to: URL(fileURLWithPath: part + ".resume"))
        try Data("http://127.0.0.1:1/elsewhere".utf8).write(to: URL(fileURLWithPath: part + ".resume-url"))
        try t.transfer(url: url("/quick"), to: part, size: 0) { _, _ in }
        XCTAssertEqual(try String(contentsOfFile: part, encoding: .utf8), "one two three")
    }

    /// What the system holds of a file is counted: a transfer under way,
    /// and resume data kept for one.
    func testHeld() throws {
        let t = transfers()
        let dir = temporaryFolder(self)
        let kept = dir.appendingPathComponent("kept.part").path
        let plist = try PropertyListSerialization.data(fromPropertyList: ["NSURLSessionResumeBytesReceived": 1234], format: .binary, options: 0)
        try plist.write(to: URL(fileURLWithPath: kept + ".resume"))
        XCTAssertEqual(t.held(partPath: kept), 1234)
        XCTAssertEqual(t.held(partPath: dir.appendingPathComponent("none.part").path), 0)

        let part = dir.appendingPathComponent("slow.part").path
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { _ = try? t.transfer(url: self.url("/slow"), to: part, size: 0) { _, _ in }; done.signal() }
        Thread.sleep(forTimeInterval: 1.6)
        XCTAssertGreaterThan(t.held(partPath: part), 0, "a transfer under way holds nothing")
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success)
    }

    /// Discarding stops the transfer and keeps nothing to resume it.
    func testDiscard() throws {
        let t = transfers()
        let part = temporaryFolder(self).appendingPathComponent("slow.part").path
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { t.discard(partPath: part) }
        XCTAssertThrowsError(try t.transfer(url: url("/slow"), to: part, size: 0) { _, _ in })
        Thread.sleep(forTimeInterval: 0.5) // the system's report of the cancel
        for leftover in [part, part + ".resume", part + ".resume-url"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: leftover), leftover)
        }
        XCTAssertEqual(t.held(partPath: part), 0)
    }

    /// A full device is reported in the words the node recognises.
    func testAFullDeviceIsNamed() {
        for error in [NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
                      NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError),
                      NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile)] {
            XCTAssertTrue(BackgroundTransfers.describe(error).localizedDescription.contains("not enough disk space"), "\(error)")
        }
        XCTAssertFalse(BackgroundTransfers.describe(URLError(.timedOut)).localizedDescription.contains("disk space"))
    }
}
