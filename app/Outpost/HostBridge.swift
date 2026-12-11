import Foundation
import OutpostCore

/// The part of the app the node calls back into: what only the app can do
/// on an iPhone, where no other program may be started. One object, shared
/// by everything; calls arrive on the node's own threads.
final class HostBridge: NSObject, MobileHostProtocol, @unchecked Sendable {
    // MARK: Library (libkiwix)

    let library = KiwixBridge()

    func librarySetBooks(_ pathsByLine: String?, error: NSErrorPointer) -> String {
        let paths = (pathsByLine ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        return library.setBooks(paths).joined(separator: "\n")
    }

    func libraryStart(_ port: Int, root: String?) throws {
        try library.start(onPort: port, root: root ?? "")
    }

    func libraryStop() {
        library.stop()
    }

    // MARK: PDFs (PDFKit)

    func pdfPages(_ body: Data?, error: NSErrorPointer) -> String {
        do {
            let pages = try PDFBridge.pages(of: body ?? Data())
            let json = try JSONSerialization.data(withJSONObject: pages)
            return String(decoding: json, as: UTF8.self)
        } catch let e {
            fail(error, e)
            return ""
        }
    }

    // MARK: Downloads (the system's background transfers)

    var transfers = BackgroundTransfers.shared

    func transfer(_ url: String?, partPath: String?, size: Int64, sink: MobileProgressSinkProtocol?) throws {
        guard let url = url.flatMap(URL.init(string:)), let partPath else {
            throw HostError.failed("A download had no address.")
        }
        try transfers.transfer(url: url, to: partPath, size: size) { done, total in sink?.progress(done, total: total) }
    }

    func transferCancel(_ partPath: String?) {
        if let partPath { transfers.cancel(partPath: partPath) }
    }

    /// Bytes free at `path` for downloads the person asked for, as iOS
    /// counts them (space it would free on request included); -1 if unknown.
    func freeSpace(_ path: String?) -> Int64 {
        guard let path, FileManager.default.fileExists(atPath: path) else { return -1 }
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let n = values?.volumeAvailableCapacityForImportantUsage, n > 0 else { return -1 }
        return n
    }

    func transferHeld(_ partPath: String?) -> Int64 {
        partPath.map { transfers.held(partPath: $0) } ?? 0
    }

    func transferDiscard(_ partPath: String?) {
        if let partPath { transfers.discard(partPath: partPath) }
    }

    // MARK: Models (llama.cpp)

    #if targetEnvironment(simulator)
    // llama.cpp has no simulator build: the node is told models cannot run
    // here (Config.hasLLM), and shows Outpost's notes only.
    static let canRunModels = false

    func llmLoad(_ path: String?, contextTokens: Int) throws {
        throw HostError.failed("The assistant cannot run in the simulator.")
    }

    func llmUnload() {}

    func llmChat(_ messagesJSON: String?, optionsJSON: String?, sink: MobileTokenSinkProtocol?) throws {
        throw HostError.failed("The assistant cannot run in the simulator.")
    }

    func interruptModel() {}

    func llmInterrupt() {}
    #else
    static let canRunModels = true
    let llama = LlamaBridge()

    func llmLoad(_ path: String?, contextTokens: Int) throws {
        try llama.load(path: path ?? "", contextTokens: contextTokens)
    }

    func llmUnload() {
        llama.unload()
    }

    func llmChat(_ messagesJSON: String?, optionsJSON: String?, sink: MobileTokenSinkProtocol?) throws {
        try llama.chat(messagesJSON: messagesJSON ?? "[]", optionsJSON: optionsJSON ?? "{}") { sink?.token($0) ?? false }
    }

    /// Stops an answer at once, before the node unloads the model.
    func interruptModel() {
        llama.interrupt()
    }

    /// The node stops an answer before it unloads the model (the app is
    /// leaving the screen, or short of memory).
    func llmInterrupt() {
        llama.interrupt()
    }
    #endif

    /// What runs the models, as Settings shows it.
    static let modelRunnerName = "llama.cpp b13146"
}

/// Hands an error back to the node through an Objective-C error pointer.
func fail(_ pointer: NSErrorPointer, _ error: Error) {
    pointer?.pointee = error as NSError
}

enum HostError: LocalizedError {
    case notYet(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notYet(let what): return "\(what) is not available in this build."
        case .failed(let why): return why
        }
    }
}
