#if !targetEnvironment(simulator)
import Foundation
import llama

/// Runs the assistant's models on the device with llama.cpp. The node's own
/// code builds the prompt, finds the sources and checks the answer; this
/// only turns messages into text. One model at a time; calls are
/// serialized, except `interrupt`, which any thread may call.
final class LlamaBridge: @unchecked Sendable {
    enum Failure: LocalizedError {
        case notLoaded, cannotLoad(String), cannotStart, tooLong(Int, Int), template, decode(Int32)

        var errorDescription: String? {
            switch self {
            case .notLoaded: return "No model is loaded."
            case .cannotLoad(let file): return "The model file \(file) could not be loaded."
            case .cannotStart: return "The model could not start: the device may be short of memory."
            case .tooLong(let n, let max): return "The question and its sources are too long for the model (\(n) of \(max) tokens)."
            case .template: return "The model's chat template could not be applied."
            case .decode(let code): return "The model stopped with an error (\(code))."
            }
        }
    }

    private let lock = NSLock()
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var contextTokens = 0
    private let stopFlag = AtomicFlag()

    private static let backend: Void = {
        llama_backend_init()
        // llama.cpp writes a great deal to stderr; keep only errors.
        llama_log_set({ level, text, _ in
            if level == GGML_LOG_LEVEL_ERROR, let text { fputs(String(cString: text), stderr) }
        }, nil)
    }()

    init() { _ = Self.backend }

    deinit { unloadLocked() }

    /// Loads a model file with a context of that many tokens.
    func load(path: String, contextTokens: Int) throws {
        lock.lock(); defer { lock.unlock() }
        unloadLocked()
        stopFlag.clear() // a new model: what stopped the last one is over
        var mp = llama_model_default_params()
        #if arch(x86_64)
        mp.n_gpu_layers = 0 // Intel Macs: the processor; Metal there is slower
        #else
        mp.n_gpu_layers = 99 // Apple silicon: everything on the GPU
        #endif
        guard let m = llama_model_load_from_file(path, mp) else {
            throw Failure.cannotLoad((path as NSString).lastPathComponent)
        }
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(max(512, contextTokens))
        cp.n_batch = 512
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 1)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        // A long question and its sources take seconds to read in; a stop
        // must not wait for that.
        cp.abort_callback = { data in
            guard let data else { return false }
            return Unmanaged<AtomicFlag>.fromOpaque(data).takeUnretainedValue().isSet
        }
        cp.abort_callback_data = Unmanaged.passUnretained(stopFlag).toOpaque()
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m)
            throw Failure.cannotStart
        }
        model = m
        context = c
        self.contextTokens = Int(cp.n_ctx)
    }

    /// Frees the model and its context.
    func unload() {
        stopFlag.set()
        lock.lock(); defer { lock.unlock() }
        unloadLocked()
    }

    private func unloadLocked() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        context = nil
        model = nil
    }

    /// Stops the answer being written, from any thread.
    func interrupt() { stopFlag.set() }

    /// Answers the messages (JSON: [{"role","content"}]) with the sampling
    /// options (JSON, with Ollama's names), passing each piece of text to
    /// `onToken` until it returns false.
    func chat(messagesJSON: String, optionsJSON: String, onToken: (String) -> Bool) throws {
        lock.lock(); defer { lock.unlock() }
        // A stop is not cleared here: one that came before this answer (a
        // memory warning while the node got ready) still holds until a model
        // is loaded again.
        guard let model, let context else { throw Failure.notLoaded }
        if stopFlag.isSet { return }
        let vocab = llama_model_get_vocab(model)
        let messages = (try? JSONSerialization.jsonObject(with: Data(messagesJSON.utf8)) as? [[String: Any]]) ?? []
        let options = (try? JSONSerialization.jsonObject(with: Data(optionsJSON.utf8)) as? [String: Any]) ?? [:]

        let template = llama_model_chat_template(model, nil).map { String(cString: $0) }
        let prompt = try applyTemplate(model: model, messages: ThinkingSwitch.apply(messages, think: options["think"] as? Bool, template: template))
        var tokens = tokenize(vocab: vocab, text: prompt)
        let limit = options["num_predict"] as? Int ?? 450
        let room = contextTokens - tokens.count - 8
        if tokens.isEmpty || room < 16 { throw Failure.tooLong(tokens.count, contextTokens) }
        let maxNew = limit < 0 ? room : min(limit, room)

        llama_memory_clear(llama_get_memory(context), true)
        let sampler = makeSampler(vocab: vocab, options: options)
        defer { llama_sampler_free(sampler) }

        // The prompt, in batches.
        let batchSize = 512
        var i = 0
        while i < tokens.count {
            let n = min(batchSize, tokens.count - i)
            let code = tokens.withUnsafeMutableBufferPointer { buf in
                llama_decode(context, llama_batch_get_one(buf.baseAddress! + i, Int32(n)))
            }
            if stopFlag.isSet { return } // aborted part-way, or stopped between batches
            if code != 0 { throw Failure.decode(code) }
            i += n
        }

        let stops = options["stop"] as? [String] ?? []
        var out = TextOut(stops: stops)
        var token: llama_token = 0
        for _ in 0..<maxNew {
            if stopFlag.isSet { return }
            token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            let (text, stopped) = out.add(piece(vocab: vocab, token: token))
            if !text.isEmpty, !onToken(text) { return }
            if stopped { return }
            let code = withUnsafeMutablePointer(to: &token) { llama_decode(context, llama_batch_get_one($0, 1)) }
            if stopFlag.isSet { return } // aborted part-way: a stop, not a failure
            if code != 0 { throw Failure.decode(code) }
        }
        let rest = out.finish()
        if !rest.isEmpty { _ = onToken(rest) }
    }

    // MARK: - Pieces

    private func applyTemplate(model: OpaquePointer, messages: [[String: Any]]) throws -> String {
        let template = llama_model_chat_template(model, nil)
        // Strings for llama_chat_message must outlive the call.
        let roles = messages.map { strdup(($0["role"] as? String) ?? "user") }
        let contents = messages.map { strdup(($0["content"] as? String) ?? "") }
        defer { (roles + contents).forEach { free($0) } }
        var chat = zip(roles, contents).map { llama_chat_message(role: $0, content: $1) }
        let length = messages.reduce(0) { $0 + (($1["content"] as? String)?.utf8.count ?? 0) } * 2 + 1024
        var buffer = [CChar](repeating: 0, count: length)
        // A model without a template of its own gets ChatML.
        let tmpl = template ?? UnsafePointer(Self.chatml)
        var n = llama_chat_apply_template(tmpl, &chat, chat.count, true, &buffer, Int32(buffer.count))
        if n > buffer.count {
            buffer = [CChar](repeating: 0, count: Int(n) + 1)
            n = llama_chat_apply_template(tmpl, &chat, chat.count, true, &buffer, Int32(buffer.count))
        }
        guard n > 0 else { throw Failure.template }
        return String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static let chatml = strdup("chatml")!

    private func tokenize(vocab: OpaquePointer?, text: String) -> [llama_token] {
        let count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(count) + 8)
        var n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), true, true)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, count, &tokens, Int32(tokens.count), true, true)
        }
        return n > 0 ? Array(tokens.prefix(Int(n))) : []
    }

    private func piece(vocab: OpaquePointer?, token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if n < 0 {
            buffer = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return n > 0 ? buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) } : []
    }

    /// Ollama's option names, as the node sends them.
    private func makeSampler(vocab: OpaquePointer?, options: [String: Any]) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        let number = { (key: String) -> Double? in (options[key] as? NSNumber)?.doubleValue }
        let repeatPenalty = Float(number("repeat_penalty") ?? 1.1)
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, repeatPenalty, 0, 0))
        let temperature = number("temperature") ?? 0.8
        if temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(Int32(number("top_k") ?? 40)))
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(Float(number("top_p") ?? 0.9), 1))
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(temperature)))
            let seed = (options["seed"] as? NSNumber).map { UInt32(truncatingIfNeeded: $0.intValue) } ?? UInt32.random(in: 0...UInt32.max)
            llama_sampler_chain_add(chain, llama_sampler_init_dist(seed))
        }
        return chain
    }
}

/// Turns the model's pieces into text: whole UTF-8 characters only, and
/// nothing that might be the start of a stop string until it is clear it
/// is not.
struct TextOut {
    let stops: [String]
    private var bytes: [UInt8] = []
    private var held = ""

    init(stops: [String]) { self.stops = stops.filter { !$0.isEmpty } }

    /// Adds a piece; returns the text that can be shown now, and whether a
    /// stop string was reached.
    mutating func add(_ piece: [UInt8]) -> (String, Bool) {
        bytes += piece
        let complete = completeUTF8Prefix(bytes)
        guard complete > 0 else { return ("", false) }
        held += String(decoding: bytes[..<complete], as: UTF8.self)
        bytes.removeFirst(complete)
        for stop in stops {
            if let r = held.range(of: stop) {
                let before = String(held[..<r.lowerBound])
                held = ""
                return (before, true)
            }
        }
        // Keep back the longest tail that could still grow into a stop string.
        var keep = 0
        for stop in stops {
            for k in stride(from: min(stop.count - 1, held.count), through: 1, by: -1) where held.hasSuffix(String(stop.prefix(k))) {
                keep = max(keep, k)
                break
            }
        }
        let shown = String(held.dropLast(keep))
        held = String(held.suffix(keep))
        return (shown, false)
    }

    /// What is left when the answer ends.
    mutating func finish() -> String {
        let rest = held + String(decoding: bytes, as: UTF8.self)
        held = ""
        bytes = []
        return rest
    }

    /// How many leading bytes form whole UTF-8 characters.
    private func completeUTF8Prefix(_ b: [UInt8]) -> Int {
        var i = b.count
        var back = 0
        while i > 0, back < 4 {
            i -= 1; back += 1
            let byte = b[i]
            if byte & 0b1100_0000 != 0b1000_0000 { // a lead byte or ASCII
                let need = byte < 0x80 ? 1 : byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
                return back >= need ? b.count : i
            }
        }
        return b.count
    }
}
#endif

/// A flag any thread can set and read.
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func clear() { lock.lock(); value = false; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
