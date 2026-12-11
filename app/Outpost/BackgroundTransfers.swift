import Foundation

/// Large downloads (archives and AI models), handed to the system's
/// background transfer service: they carry on while the phone is locked, and
/// even after iOS has closed the app to save memory. The node asks for a file
/// and waits; it checks what arrives itself.
///
/// Each transfer is known by the file it fills (`partPath`). Asking again for
/// a file already being fetched joins that transfer, which is what happens
/// when the app starts again while the system is still downloading for it.
final class BackgroundTransfers: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundTransfers(identifier: "org.projectoutpost.app.transfers")

    struct Failed: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class Waiter {
        let done = DispatchSemaphore(value: 0)
        var error: Error?
        let progress: (Int64, Int64) -> Void
        init(progress: @escaping (Int64, Int64) -> Void) { self.progress = progress }
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var waiters: [String: [Waiter]] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var arrived: Set<String> = []       // files moved into place, not yet reported
    private var failures: [String: Error] = [:] // set before the task completes
    /// How many transfers this object has started: for tests.
    private(set) var tasksStarted = 0
    /// Called once the system has delivered every event for the session
    /// (iOS relaunched the app in the background for them).
    var finishedEvents: (() -> Void)?

    init(identifier: String) {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForResource = 7 * 24 * 3600
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    // MARK: - Asking

    /// Downloads `url` into `partPath`, returning once the whole file is there.
    func transfer(url: URL, to partPath: String, size: Int64, progress: @escaping (Int64, Int64) -> Void) throws {
        let waiter = Waiter(progress: progress)
        lock.lock()
        waiters[partPath, default: []].append(waiter)
        let running = tasks[partPath] != nil
        lock.unlock()
        if !running { start(url: url, partPath: partPath, size: size) }
        waiter.done.wait()
        if let error = waiter.error { throw error }
    }

    /// Stops the transfer into `partPath`. What arrived is kept for later.
    func cancel(partPath: String) {
        lock.lock()
        let task = tasks[partPath]
        failures[partPath] = Failed(message: "The download was cancelled.")
        lock.unlock()
        task?.cancel { data in
            if let data { try? data.write(to: Self.resumeFile(partPath)) }
        }
    }

    private func start(url: URL, partPath: String, size: Int64) {
        // A transfer the system is already doing for this file (the app was
        // closed and started again) is joined, not started twice.
        let existing = DispatchSemaphore(value: 0)
        var adopted: URLSessionDownloadTask?
        session.getAllTasks { all in
            adopted = all.compactMap { $0 as? URLSessionDownloadTask }
                .first { $0.taskDescription == partPath && ($0.state == .running || $0.state == .suspended) }
            existing.signal()
        }
        existing.wait()
        lock.lock()
        if tasks[partPath] != nil { lock.unlock(); return } // another caller started it meanwhile
        let task: URLSessionDownloadTask
        if let adopted {
            task = adopted
        } else if let data = try? Data(contentsOf: Self.resumeFile(partPath)) {
            try? FileManager.default.removeItem(at: Self.resumeFile(partPath))
            task = session.downloadTask(withResumeData: data)
            tasksStarted += 1
        } else {
            task = session.downloadTask(with: url)
            tasksStarted += 1
        }
        task.taskDescription = partPath
        if size > 0 { task.countOfBytesClientExpectsToReceive = size }
        tasks[partPath] = task
        failures[partPath] = nil
        lock.unlock()
        task.resume()
    }

    private static func resumeFile(_ partPath: String) -> URL {
        URL(fileURLWithPath: partPath + ".resume")
    }

    // MARK: - The system's reports

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let part = downloadTask.taskDescription else { return }
        lock.lock()
        let list = waiters[part] ?? []
        lock.unlock()
        let total = max(totalBytesExpectedToWrite, 0)
        list.forEach { $0.progress(totalBytesWritten, total) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let part = downloadTask.taskDescription else { return }
        // The file at `location` is removed when this returns: move it now.
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        var failure: Error?
        if (200..<300).contains(status) {
            let dest = URL(fileURLWithPath: part)
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: location, to: dest)
            } catch {
                failure = error
            }
        } else {
            failure = Failed(message: "The server answered \(status).")
        }
        lock.lock()
        if let failure { failures[part] = failure } else { arrived.insert(part) }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let part = task.taskDescription else { return }
        if let data = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: Self.resumeFile(part))
        }
        lock.lock()
        let ok = arrived.remove(part) != nil
        let result: Error? = ok ? nil : (failures[part] ?? error ?? Failed(message: "The download did not finish."))
        failures[part] = nil
        if tasks[part] === task { tasks[part] = nil }
        let list = waiters.removeValue(forKey: part) ?? []
        lock.unlock()
        for waiter in list {
            waiter.error = result
            waiter.done.signal()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.finishedEvents?()
            self.finishedEvents = nil
        }
    }
}
