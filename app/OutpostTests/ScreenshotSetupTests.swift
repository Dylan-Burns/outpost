import XCTest
@testable import Outpost

/// Fills the app's own data folder with a small real library and a map, for
/// App Store screenshots: run it, then launch the app (optionally with
/// OUTPOST_START_PATH) and take the pictures. Runs only with
/// OUTPOST_SCREENSHOT_SETUP=1 (TEST_RUNNER_ prefixed for xcodebuild), since
/// it downloads about 600 MB into the real folder.
@MainActor
final class ScreenshotSetupTests: XCTestCase {
    func testSetUpALibraryForScreenshots() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OUTPOST_SCREENSHOT_SETUP"] == "1", "fills the app's own folder")
        let dir = NodeController.defaultDataDir
        try? FileManager.default.removeItem(at: dir)
        FirstRunNotice.understood()
        let node = NodeController(dataDir: dir)
        await node.start()
        defer { node.stop() }
        let api = try NodeAPI(node)
        let (code, chosen) = try await api.post("/api/setup/complete", [
            "nodeName": Device.name, "apps": ["library": true, "maps": true, "assistant": true],
            "selection": ["wikipedia": "", "tiers": [String: String](), "regions": ["map-usa-dc"], "models": [String](),
                          "extra": ["zimgit-medicine_en", "zimgit-water_en", "wikipedia_en_knots_maxi", "nhs.uk_en_medicines",
                                  "zimgit-food-preparation_en", "irp.fas.org_en_military-medicine", "ham.stackexchange.com_en_all",
                                  "sustainability.stackexchange.com_en_all", "wiktionary_en-simple_all_nopic", "based.cooking_en_all"]],
        ])
        XCTAssertEqual(code, 200, "\(String(describing: chosen))")
        try await waitUntil("the library and the map to download", timeout: 1800) {
            let jobs = (try await api.get("/api/jobs") as? [String: Any])?["jobs"] as? [[String: Any]] ?? []
            if let failed = jobs.first(where: { $0["state"] as? String == "failed" }) { XCTFail("failed: \(failed)"); return true }
            return !jobs.isEmpty && jobs.allSatisfy { $0["state"] as? String == "done" }
        }
        step("ready for screenshots in \(dir.path)")
    }
}
