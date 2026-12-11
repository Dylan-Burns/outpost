import WebKit
import XCTest
@testable import Outpost

/// Milestone M1 of the plan, through the node inside the app as the pages
/// use it: choose a small archive and the world map, wait for both to
/// download, then search the archive and open the result (the archive's own index
/// holds only its HTML; the words inside its PDFs are the assistant's). It downloads
/// about 60 MB from Kiwix and the Outpost website, so it runs only when
/// OUTPOST_NETWORK_TESTS=1 is set (TEST_RUNNER_OUTPOST_NETWORK_TESTS=1 for
/// xcodebuild).
@MainActor
final class MilestoneTests: XCTestCase {
    func testLibraryAndMapOnTheDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OUTPOST_NETWORK_TESTS"] == "1", "needs the internet")
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let api = try NodeAPI(node)
        step("node started at \(api.base)")

        // The same request the wizard's last step sends.
        let (code, chosen) = try await api.post("/api/setup/complete", [
            "nodeName": "Test iPhone", "apps": ["library": true, "maps": true, "assistant": false],
            "selection": ["wikipedia": "", "tiers": [String: String](), "regions": [String](), "models": [String](),
                          "extra": ["zimgit-water_en", "map-assets", "map-world"]],
        ])
        XCTAssertEqual(code, 200, "\(String(describing: chosen))")
        step("selection sent")

        try await waitUntil("the downloads to finish", timeout: 900) {
            let jobs = (try await api.get("/api/jobs") as? [String: Any])?["jobs"] as? [[String: Any]] ?? []
            let failed = jobs.filter { $0["state"] as? String == "failed" }
            if !failed.isEmpty { XCTFail("failed: \(failed)"); return true }
            return jobs.allSatisfy { !["queued", "running", "waiting"].contains($0["state"] as? String ?? "") }
        }
        step("downloads finished")
        try await waitUntil("the library to open the archive", timeout: 60) {
            let system = try await api.get("/api/system") as? [String: Any]
            return (system?["library"] as? [String: Any])?["books"] as? Int == 1
        }

        // Search, as the Search page does, and open the first result in a
        // web view with the reader's pass, as the reader does.
        let search = try await api.get("/api/search?q=water") as? [String: Any]
        let results = search?["results"] as? [[String: Any]] ?? []
        let path = try XCTUnwrap(results.first?["path"] as? String, "no result for water")
        step("search found \(path)")
        let reader = PageLoader()
        await node.giveReaderPass(to: reader.webView.configuration.websiteDataStore)
        try await reader.load(try XCTUnwrap(URL(string: node.libraryURL!.absoluteString + path)))
        step("reader loaded the page")
        // The archive's home page draws its list with a script.
        try await waitUntil("the page to show its text", timeout: 20) {
            let text = try await reader.run("return document.title + ' ' + document.body.textContent") as? String
            return text?.localizedCaseInsensitiveContains("water") == true
        }

        // The world map, cut inside the app, is served to the map page.
        var req = URLRequest(url: URL(string: "/maps/files/map-world.pmtiles", relativeTo: api.base)!)
        req.setValue("outpost_owner=\(api.owner)", forHTTPHeaderField: "Cookie")
        req.setValue("bytes=0-6", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "PMTiles")
    }
}
