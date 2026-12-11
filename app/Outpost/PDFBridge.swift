import Foundation
import PDFKit

/// Reads the text of a PDF's pages with the system's own reader, for the
/// assistant's index of the manuals inside archives. On a computer the node
/// reads PDFs in a child process it can kill; an app cannot start one, so a
/// document is given a time and page limit instead.
enum PDFBridge {
    enum Failure: LocalizedError {
        case notAPDF, tooLong, tooManyPages(Int)

        var errorDescription: String? {
            switch self {
            case .notAPDF: return "This is not a PDF the system can read."
            case .tooLong: return "This PDF took too long to read."
            case .tooManyPages(let n): return "This PDF has \(n) pages, more than are read."
            }
        }
    }

    private static let queue = DispatchQueue(label: "org.projectoutpost.pdf", qos: .utility, attributes: .concurrent)

    /// The text of each page, in order.
    static func pages(of data: Data, timeout: TimeInterval = 20, maxPages: Int = 2000) throws -> [String] {
        var result: Result<[String], Error> = .failure(Failure.tooLong)
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        queue.async {
            let read: Result<[String], Error>
            if let doc = PDFDocument(data: data), doc.pageCount > 0 {
                if doc.pageCount > maxPages {
                    read = .failure(Failure.tooManyPages(doc.pageCount))
                } else {
                    read = .success((0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" })
                }
            } else {
                read = .failure(Failure.notAPDF)
            }
            lock.lock(); result = read; lock.unlock()
            done.signal()
        }
        // A document that takes too long is left to finish on its own; the
        // node moves on.
        if done.wait(timeout: .now() + timeout) == .timedOut { throw Failure.tooLong }
        lock.lock(); defer { lock.unlock() }
        return try result.get()
    }
}
