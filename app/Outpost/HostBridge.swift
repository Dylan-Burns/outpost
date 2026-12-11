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

    func libraryStart(_ port: Int) throws {
        try library.start(onPort: port)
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

    // MARK: Models (llama.cpp)

    func llmLoad(_ path: String?, contextTokens: Int) throws {
        throw HostError.notYet("The model runner")
    }

    func llmUnload() {}

    func llmChat(_ messagesJSON: String?, optionsJSON: String?, sink: MobileTokenSinkProtocol?) throws {
        throw HostError.notYet("The model runner")
    }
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
