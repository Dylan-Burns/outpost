import XCTest
@testable import Outpost

#if !targetEnvironment(simulator)
/// Measures each of the catalog's smaller models on this device: the memory
/// it takes loaded with the context answers use, the time to load, and how
/// fast it writes. Downloads 1 to 2.5 GB per model, so it runs only with
/// OUTPOST_MEASURE_MODELS=1 (TEST_RUNNER_OUTPOST_MEASURE_MODELS=1 for
/// xcodebuild). Results are printed as [outpost measure] lines.
@MainActor
final class ModelMeasurementTests: XCTestCase {
    func testMeasureModels() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OUTPOST_MEASURE_MODELS"] == "1", "downloads several GB")
        // OUTPOST_MEASURE_ONLY=qwen3:1.7b,... measures just those.
        let only = (ProcessInfo.processInfo.environment["OUTPOST_MEASURE_ONLY"] ?? "").split(separator: ",").map(String.init)
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        let api = try NodeAPI(node)
        let catalog = try await api.get("/api/catalog") as? [String: Any]
        let items = ((catalog?["catalog"] as? [String: Any])?["items"] as? [[String: Any]] ?? [])
            .filter { $0["kind"] as? String == "model" && $0["url"] != nil && ($0["ramGB"] as? Int ?? 99) <= 8 }
            .filter { only.isEmpty || only.contains($0["model"] as? String ?? "") }
        node.stop()
        let allowance = MemoryBudget.allowance()
        print("[outpost measure] device allowance \(allowance / 1_000_000) MB, footprint now \(MemoryBudget.footprint() / 1_000_000) MB")
        let story = #"[{"role":"user","content":"In a few sentences: how do you make water from a stream safe to drink?"}]"#
        for item in items {
            let name = item["model"] as? String ?? "?"
            let url = try XCTUnwrap(URL(string: item["url"] as? String ?? ""))
            let started = Date()
            let (file, _) = try await URLSession.shared.download(from: url)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
            let downloaded = Date().timeIntervalSince(started)
            defer { try? FileManager.default.removeItem(at: file) }
            let llama = LlamaBridge()
            let before = MemoryBudget.footprint()
            let loadStart = Date()
            do {
                try llama.load(path: file.path, contextTokens: 8192)
            } catch {
                print("[outpost measure] \(name): FAILED to load (\(error.localizedDescription)); allowance \(allowance / 1_000_000) MB")
                continue
            }
            let loadTime = Date().timeIntervalSince(loadStart)
            var tokens = 0
            var first: TimeInterval?
            let answerStart = Date()
            var text = ""
            try llama.chat(messagesJSON: story, optionsJSON: #"{"temperature":0.2,"num_predict":160,"think":false}"#) { piece in
                if first == nil { first = Date().timeIntervalSince(answerStart) }
                tokens += 1; text += piece; return true
            }
            let answerTime = Date().timeIntervalSince(answerStart) - (first ?? 0)
            let peak = MemoryBudget.footprint()
            llama.unload()
            let line = String(format: "%@: file %.2f GB (downloaded in %.0f s), load %.1f s, footprint +%d MB (peak %d MB of %d MB allowed), first words after %.1f s, %.1f pieces/s",
                              name, Double(size) / 1e9, downloaded, loadTime, (peak - before) / 1_000_000, peak / 1_000_000,
                              allowance / 1_000_000, first ?? -1, answerTime > 0 ? Double(max(tokens - 1, 0)) / answerTime : 0)
            print("[outpost measure] " + line)
            print("[outpost measure] \(name) said: \(text.prefix(160).replacingOccurrences(of: "\n", with: " "))")
            // Asked not to think, a model does not reason at length first.
            let reasoning = text.range(of: "</think>").map { text[..<$0.lowerBound].count } ?? 0
            XCTAssertLessThan(reasoning, 40, "\(name) reasoned before answering although asked not to")
        }
    }
}
#endif
