import Foundation
import PDFKit

/// Reads the text of a PDF's pages with the system's own reader, for the
/// assistant's index of the manuals inside archives. On a computer the node
/// reads PDFs in a child process it can kill; an app cannot start one, so a
/// document is given a time and page limit instead, and at most two are
/// read at once.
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

    private static let readers: OperationQueue = {
        let q = OperationQueue()
        q.name = "org.projectoutpost.pdf"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    // How many documents were started and the most read at once: for tests.
    private static let counterLock = NSLock()
    private static var running = 0
    private(set) static var peakRunning = 0
    private(set) static var started = 0

    static func resetCounters() {
        counterLock.lock(); peakRunning = 0; started = 0; counterLock.unlock()
    }

    private static func count(_ delta: Int) {
        counterLock.lock()
        if delta > 0 { started += 1 }
        running += delta
        peakRunning = max(peakRunning, running)
        counterLock.unlock()
    }

    /// The text of each page, in order.
    static func pages(of data: Data, timeout: TimeInterval = 20, maxPages: Int = 2000) throws -> [String] {
        let lock = NSLock()
        var result: Result<[String], Error> = .failure(Failure.tooLong)
        let done = DispatchSemaphore(value: 0)
        let op = BlockOperation()
        op.addExecutionBlock { [unowned op] in
            // The caller may have given up while this waited for its turn.
            guard !op.isCancelled else { return }
            count(1)
            defer { count(-1) }
            let read: Result<[String], Error>
            if let doc = PDFDocument(data: data), doc.pageCount > 0 {
                if doc.pageCount > maxPages {
                    read = .failure(Failure.tooManyPages(doc.pageCount))
                } else {
                    var pages: [String] = []
                    for i in 0..<doc.pageCount {
                        if op.isCancelled { return } // the caller has gone
                        pages.append(doc.page(at: i)?.string ?? "")
                    }
                    read = .success(pages)
                }
            } else {
                read = .failure(Failure.notAPDF)
            }
            lock.lock(); result = read; lock.unlock()
            done.signal()
        }
        readers.addOperation(op)
        if done.wait(timeout: .now() + timeout) == .timedOut {
            op.cancel()
            throw Failure.tooLong
        }
        lock.lock(); defer { lock.unlock() }
        return try result.get()
    }
}
