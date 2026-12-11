import XCTest
@testable import Outpost

#if !targetEnvironment(simulator)
/// The model runner, with llama.cpp's 19 MB test model. llama.cpp has no
/// simulator build, so these run on a Mac (and on a device).
final class LlamaBridgeTests: XCTestCase {
    private var llama: LlamaBridge!

    override func setUpWithError() throws {
        llama = LlamaBridge()
        let model = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "test-model", withExtension: "gguf"),
                                  "run scripts/build-apple.sh to fetch the test model")
        try llama.load(path: model.path, contextTokens: 2048)
    }

    override func tearDown() { llama.unload(); llama = nil }

    private let story = #"[{"role":"user","content":"Once upon a time"}]"#

    func testAnswersFromATinyModel() throws {
        var text = ""
        try llama.chat(messagesJSON: story, optionsJSON: #"{"temperature":0,"num_predict":24}"#) { text += $0; return true }
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "no answer")
    }

    /// The same question with temperature 0 gives the same answer.
    func testTemperatureZeroIsRepeatable() throws {
        var a = "", b = ""
        try llama.chat(messagesJSON: story, optionsJSON: #"{"temperature":0,"num_predict":16}"#) { a += $0; return true }
        try llama.chat(messagesJSON: story, optionsJSON: #"{"temperature":0,"num_predict":16}"#) { b += $0; return true }
        XCTAssertEqual(a, b)
    }

    func testStopsWhenAsked() throws {
        var pieces = 0
        let start = Date()
        try llama.chat(messagesJSON: story, optionsJSON: #"{"num_predict":400}"#) { _ in pieces += 1; return false }
        XCTAssertEqual(pieces, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    /// A stop string ends the answer before it is written out.
    func testStopStrings() throws {
        var text = ""
        try llama.chat(messagesJSON: story, optionsJSON: #"{"temperature":0,"num_predict":60,"stop":["."]}"#) { text += $0; return true }
        XCTAssertFalse(text.contains("."), text)
    }

    /// Another thread can stop an answer in the middle (a memory warning).
    func testInterruptFromAnotherThread() throws {
        var pieces = 0
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { self.llama.interrupt() }
        let start = Date()
        try llama.chat(messagesJSON: story, optionsJSON: #"{"num_predict":-1}"#) { _ in pieces += 1; Thread.sleep(forTimeInterval: 0.02); return true }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "the answer kept going after interrupt")
        XCTAssertGreaterThan(pieces, 0)
    }

    /// A stop that comes before the answer starts (a memory warning while
    /// the node was still getting ready) is not forgotten: the answer does
    /// not start. Loading the model again clears it.
    func testAStopBeforeTheAnswerSticks() throws {
        llama.interrupt()
        var pieces = 0
        try llama.chat(messagesJSON: story, optionsJSON: #"{"num_predict":20}"#) { _ in pieces += 1; return true }
        XCTAssertEqual(pieces, 0, "the answer started after a stop")
        try llama.load(path: Bundle(for: Self.self).url(forResource: "test-model", withExtension: "gguf")!.path, contextTokens: 2048)
        try llama.chat(messagesJSON: story, optionsJSON: #"{"num_predict":8}"#) { _ in pieces += 1; return true }
        XCTAssertGreaterThan(pieces, 0, "no answer after loading again")
    }

    func testUnloadFreesMemory() throws {
        llama.unload()
        let before = MemoryBudget.footprint()
        try llama.load(path: Bundle(for: Self.self).url(forResource: "test-model", withExtension: "gguf")!.path, contextTokens: 8192)
        var text = ""
        try llama.chat(messagesJSON: story, optionsJSON: #"{"num_predict":4}"#) { text += $0; return true }
        let loaded = MemoryBudget.footprint()
        llama.unload()
        let after = MemoryBudget.footprint()
        XCTAssertGreaterThan(loaded - before, 20 << 20, "loading used less memory than expected (\(loaded - before) bytes)")
        XCTAssertLessThan(after - before, (loaded - before) / 2, "unloading kept \(after - before) of \(loaded - before) bytes")
    }

    func testABadFileIsAnError() throws {
        let bad = temporaryFolder(self).appendingPathComponent("bad.gguf")
        try Data("GGUF but nothing else".utf8).write(to: bad)
        let other = LlamaBridge()
        XCTAssertThrowsError(try other.load(path: bad.path, contextTokens: 512))
        XCTAssertThrowsError(try other.chat(messagesJSON: story, optionsJSON: "{}") { _ in true })
    }
}
#endif

/// Models that think (Qwen3) are asked not to when the node says so; others
/// are left alone.
final class ThinkingTests: XCTestCase {
    private let messages: [[String: Any]] = [["role": "system", "content": "Be brief."], ["role": "user", "content": "How do I purify water?"]]

    func testAThinkingModelIsAskedNotTo() {
        let qwen = "{% if enable_thinking %}<think>\n\n</think>{% endif %}"
        let out = ThinkingSwitch.apply(messages, think: false, template: qwen)
        XCTAssertEqual(out.last?["content"] as? String, "How do I purify water? /no_think")
        XCTAssertEqual(out.first?["content"] as? String, "Be brief.")
    }

    func testOtherModelsAndRequestsAreLeftAlone() {
        let plain = "{{ bos_token }}{% for m in messages %}{{ m.content }}{% endfor %}"
        XCTAssertEqual(ThinkingSwitch.apply(messages, think: false, template: plain).last?["content"] as? String, "How do I purify water?")
        let qwen = "<think></think>"
        XCTAssertEqual(ThinkingSwitch.apply(messages, think: nil, template: qwen).last?["content"] as? String, "How do I purify water?")
        XCTAssertEqual(ThinkingSwitch.apply(messages, think: false, template: nil).last?["content"] as? String, "How do I purify water?")
    }
}

final class MemoryBudgetTests: XCTestCase {
    func testAllowanceIsSensible() {
        let allowance = MemoryBudget.allowance()
        XCTAssertGreaterThan(allowance, 512 << 20)
        XCTAssertLessThanOrEqual(UInt64(allowance), ProcessInfo.processInfo.physicalMemory)
    }
}
