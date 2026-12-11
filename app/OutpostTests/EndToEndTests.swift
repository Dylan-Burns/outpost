import WebKit
import XCTest
@testable import Outpost

/// A first run to offline use, as a person goes through it, against a small
/// signed Outpost world served on this machine (node/mobile/cmd/apple-fixture).
/// Runs when OUTPOST_FIXTURE_URL and OUTPOST_FIXTURE_KEY are set
/// (TEST_RUNNER_ prefixed for xcodebuild); scripts/test-apple.sh does that.
@MainActor
final class EndToEndTests: XCTestCase {
    func testFirstRunToOffline() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let site = env["OUTPOST_FIXTURE_URL"], let key = env["OUTPOST_FIXTURE_KEY"] else {
            throw XCTSkip("no fixture: run scripts/test-apple.sh")
        }
        let dir = temporaryFolder(self)
        let node = NodeController(dataDir: dir, site: site, testKey: key)
        await node.start()
        let api = try NodeAPI(node)
        step("node started")

        // The wizard's first selection, as the app offers it, and what the
        // node can do here.
        let catalog = try await api.get("/api/catalog") as? [String: Any]
        let pocket = try XCTUnwrap(catalog?["pocket"] as? [String: Any], "no first selection offered")
        let status = try await api.get("/api/status") as? [String: Any]
        let assistant = status?["aiAvailable"] as? Bool == true
        XCTAssertEqual(assistant, HostBridge.canRunModels)
        let (code, chosen) = try await api.post("/api/setup/complete", [
            "nodeName": "Test", "selection": pocket,
            "apps": ["library": true, "maps": true, "assistant": assistant],
        ])
        XCTAssertEqual(code, 200, "\(String(describing: chosen))")
        let items = (chosen as? [String: Any])?["items"] as? [String] ?? []
        XCTAssertTrue(items.contains("test-archive") && items.contains("map-world"), "the first selection: \(items)")
        XCTAssertEqual(items.contains("model-test"), assistant, "the first selection: \(items)")

        try await waitUntil("the downloads to finish", timeout: 300) {
            let jobs = (try await api.get("/api/jobs") as? [String: Any])?["jobs"] as? [[String: Any]] ?? []
            if let failed = jobs.first(where: { $0["state"] as? String == "failed" }) { XCTFail("failed: \(failed)"); return true }
            return !jobs.isEmpty && jobs.allSatisfy { $0["state"] as? String == "done" }
        }
        step("downloads finished")

        // The internet goes.
        _ = try? await URLSession.shared.data(from: URL(string: site + "/offline")!)

        try await waitUntil("the library to open the archive", timeout: 60) {
            let system = try await api.get("/api/system") as? [String: Any]
            return (system?["library"] as? [String: Any])?["books"] as? Int == 1
        }
        let search = try await api.get("/api/search?q=chlorine") as? [String: Any]
        let path = try XCTUnwrap((search?["results"] as? [[String: Any]])?.first?["path"] as? String, "no result for chlorine")
        let reader = PageLoader()
        await node.giveReaderPass(to: reader.webView.configuration.websiteDataStore)
        try await reader.load(try XCTUnwrap(URL(string: node.libraryURL!.absoluteString + path)))
        let text = try await reader.run("return document.body.textContent") as? String
        XCTAssertTrue(text?.contains("Boil water") == true, "the archive's page: \(text ?? "")")
        step("searched and read offline")

        // Each book on the Library page opens (its link uses the name
        // without the date).
        let library = try await api.get("/api/library") as? [String: Any]
        let book = try XCTUnwrap((library?["books"] as? [[String: Any]])?.first, "the Library page lists no book")
        let bookPath = try XCTUnwrap(book["path"] as? String)
        try await reader.load(try XCTUnwrap(URL(string: node.libraryURL!.absoluteString + bookPath + "/")))
        let home = try await reader.run("return document.title + ' ' + document.body.textContent") as? String
        XCTAssertFalse(home?.localizedCaseInsensitiveContains("not found") ?? true, "the Library page's link: \(home ?? "")")
        XCTAssertTrue(home?.contains("Boil water") == true, "the book's main page: \(home ?? "")")

        // The map was cut inside the app from the planet, and is served.
        var req = URLRequest(url: URL(string: "/maps/files/map-world.pmtiles", relativeTo: api.base)!)
        req.setValue("outpost_owner=\(api.owner)", forHTTPHeaderField: "Cookie")
        req.setValue("bytes=0-6", forHTTPHeaderField: "Range")
        let (map, _) = try await URLSession.shared.data(for: req)
        XCTAssertEqual(String(decoding: map, as: UTF8.self), "PMTiles")

        // The assistant answers through the node, offline (where models run).
        if assistant {
            let answer = try await ask(api, "Tell me a short story about a fox in the snow.")
            XCTAssertFalse(answer.contains("event: error"), answer)
            XCTAssertTrue(answer.contains("event: token") || answer.contains("event: noteanswer"), answer)
            step("the assistant answered")
        }

        // The app is closed and opened again, still offline: all still there.
        node.stop()
        let again = NodeController(dataDir: dir, site: site, testKey: key)
        await again.start()
        defer { again.stop() }
        let api2 = try NodeAPI(again)
        try await waitUntil("the library after starting again", timeout: 60) {
            let system = try await api2.get("/api/system") as? [String: Any]
            return (system?["library"] as? [String: Any])?["books"] as? Int == 1
        }
        step("started again offline")
    }

    /// Asks the assistant as the Assistant page does, and returns the whole
    /// event stream of its answer.
    private func ask(_ api: NodeAPI, _ question: String) async throws -> String {
        let status = try await api.get("/api/status") as? [String: Any]
        var req = URLRequest(url: URL(string: "/api/assistant/chat", relativeTo: api.base)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("outpost_owner=\(api.owner)", forHTTPHeaderField: "Cookie")
        req.setValue(api.base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(status?["csrf"] as? String ?? "", forHTTPHeaderField: "X-CSRF-Token")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["question": question])
        let (data, _) = try await URLSession.shared.data(for: req)
        return String(decoding: data, as: UTF8.self)
    }
}
