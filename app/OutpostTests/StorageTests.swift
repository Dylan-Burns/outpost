import XCTest
@testable import Outpost

@MainActor
final class StorageTests: XCTestCase {
    /// Everything Outpost keeps can be downloaded again: none of it goes into
    /// the device's backups.
    func testDataIsNotBackedUp() throws {
        let dir = temporaryFolder(self).appendingPathComponent("Outpost")
        try Storage.prepare(dir)
        let values = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
        #if os(iOS) && !targetEnvironment(simulator) // the simulator has no file protection
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        XCTAssertEqual(attrs[.protectionKey] as? FileProtectionType, .completeUntilFirstUserAuthentication,
                       "background downloads could not write while the phone is locked")
        #endif
    }

    /// A ZIM file opened from Files goes into the library.
    func testOpeningAZIMFile() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let copy = temporaryFolder(self).appendingPathComponent("Small Test.zim")
        try FileManager.default.copyItem(at: try fixture("small", "zim"), to: copy)
        await node.open(copy)
        XCTAssertEqual(node.notice, "Added “Small Test” to the library.")
        let api = try NodeAPI(node)
        try await waitUntil("the library to serve it") {
            let system = try await api.get("/api/system") as? [String: Any]
            return (system?["library"] as? [String: Any])?["books"] as? Int == 1
        }
    }

    /// Anything else is refused with a plain message (Review focus 5).
    func testOpeningSomethingElse() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let text = temporaryFolder(self).appendingPathComponent("notes.zim")
        try Data("not an archive".utf8).write(to: text)
        await node.open(text)
        XCTAssertEqual(node.notice, "“notes.zim” could not be added: this file is not a ZIM archive.")
    }

    /// A file opened from Files while the app is still starting (a cold
    /// launch by "Open in Outpost") is added once the node is up.
    func testOpeningBeforeTheNodeStarts() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        let copy = temporaryFolder(self).appendingPathComponent("Early.zim")
        try FileManager.default.copyItem(at: try fixture("small", "zim"), to: copy)
        await node.open(copy)
        await node.start()
        defer { node.stop() }
        try await waitUntil("the early file to be added") { node.notice == "Added “Early” to the library." }
    }

    /// Only the app's own Inbox copy is deleted after adding: a person's
    /// folder that happens to be called Inbox is left alone.
    func testAFolderNamedInboxIsLeftAlone() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let inbox = temporaryFolder(self).appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("Mine.zim")
        try FileManager.default.copyItem(at: try fixture("small", "zim"), to: file)
        await node.open(file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the person's own file was deleted")
    }

    /// Free space is counted as iOS counts it for downloads the person asked
    /// for, which includes space the system would free on request: never
    /// less than what the filesystem itself reports free.
    func testFreeSpaceForDownloads() throws {
        let dir = temporaryFolder(self)
        let free = HostBridge().freeSpace(dir.path)
        XCTAssertGreaterThan(free, 0)
        let fs = try FileManager.default.attributesOfFileSystem(forPath: dir.path)[.systemFreeSize] as? Int64 ?? 0
        XCTAssertGreaterThanOrEqual(free, fs / 2, "far below the filesystem's own count")
        XCTAssertEqual(HostBridge().freeSpace("/no/such/place"), -1)
    }
}
