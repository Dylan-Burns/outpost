import XCTest
@testable import Outpost

#if !targetEnvironment(simulator)
/// The assistant on a real device, through the node as the Assistant page
/// uses it: the real catalog, a real model file downloaded by the node, a
/// question, and the answer streamed back. Downloads about 1.1 GB, so it runs
/// only with OUTPOST_ASSISTANT_TEST=1 (TEST_RUNNER_ prefixed for xcodebuild).
@MainActor
final class AssistantOnDeviceTests: XCTestCase {
    func testTheAssistantAnswersOnTheDevice() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OUTPOST_ASSISTANT_TEST"] == "1", "downloads a model")
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let api = try NodeAPI(node)
        let status = try await api.get("/api/status") as? [String: Any]
        XCTAssertEqual(status?["aiAvailable"] as? Bool, true, "the node says models cannot run here")

        let (code, chosen) = try await api.post("/api/setup/complete", [
            "nodeName": "Test", "apps": ["library": true, "maps": false, "assistant": true],
            "selection": ["wikipedia": "", "tiers": [String: String](), "regions": [String](),
                          "models": ["model-qwen3-1-7b"], "extra": ["zimgit-water_en"]],
        ])
        XCTAssertEqual(code, 200, "\(String(describing: chosen))")
        try await waitUntil("the model and the archive to download", timeout: 1800) {
            let jobs = (try await api.get("/api/jobs") as? [String: Any])?["jobs"] as? [[String: Any]] ?? []
            if let failed = jobs.first(where: { $0["state"] as? String == "failed" }) { XCTFail("failed: \(failed)"); return true }
            return !jobs.isEmpty && jobs.allSatisfy { $0["state"] as? String == "done" }
        }
        step("model downloaded")

        // A question no note covers, so the model answers it.
        let answer = try await ask(api, "Who painted the Mona Lisa, and roughly when?")
        step("answer: " + answer.split(separator: "\n").filter { $0.hasPrefix("data:") }.prefix(12).joined(separator: " | "))
        XCTAssertFalse(answer.contains("event: error"), answer)
        XCTAssertTrue(answer.contains("event: token"), "the model wrote nothing: \(answer.prefix(600))")
        XCTAssertFalse(answer.contains("<think>"), "the answer shows the model's reasoning")
    }

    private func ask(_ api: NodeAPI, _ question: String) async throws -> String {
        let status = try await api.get("/api/status") as? [String: Any]
        var req = URLRequest(url: URL(string: "/api/assistant/chat", relativeTo: api.base)!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("outpost_owner=\(api.owner)", forHTTPHeaderField: "Cookie")
        req.setValue(api.base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(status?["csrf"] as? String ?? "", forHTTPHeaderField: "X-CSRF-Token")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["question": question])
        let (data, _) = try await URLSession.shared.data(for: req)
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
