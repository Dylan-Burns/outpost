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

    /// Errors in words the node recognises: a full device is "not enough
    /// disk space", however the system put it.
    static func describe(_ error: Error) -> Error {
        let e = error as NSError
        let full = (e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC))
            || (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError)
            || (e.domain == NSURLErrorDomain && e.code == NSURLErrorCannotWriteToFile)
            || ((e.userInfo[NSUnderlyingErrorKey] as? Error).map { describe($0) is DiskFull } ?? false)
        return full ? DiskFull() : error
    }

    struct DiskFull: LocalizedError {
        var errorDescription: String? { "not enough disk space on this device" }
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
    private var starting: Set<String> = []      // asked for, not yet handed to the system
    /// Cancels that came before the transfer was running (the node may cancel
    /// a moment before its own call to transfer arrives), for a few seconds.
    private var cancelledAt: [String: Date] = [:]
    private var arrived: Set<String> = []       // files moved into place, not yet reported
    private var failures: [String: Error] = [:] // set before the task completes
    private var discarded: Set<String> = []     // cancelled for good: keep no resume data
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
        if let at = cancelledAt.removeValue(forKey: partPath), Date().timeIntervalSince(at) < 5 {
            lock.unlock()
            throw Failed(message: "The download was cancelled.")
        }
        waiters[partPath, default: []].append(waiter)
        let mustStart = tasks[partPath] == nil && !starting.contains(partPath)
        if mustStart { starting.insert(partPath) }
        lock.unlock()
        if mustStart { start(url: url, partPath: partPath, size: size) }
        waiter.done.wait()
        if let error = waiter.error { throw error }
    }

    /// Stops the transfer into `partPath`. What arrived is kept to resume it.
    func cancel(partPath: String) {
        lock.lock()
        let task = tasks[partPath]
        if task == nil {
            cancelledAt[partPath] = Date() // start(), or a transfer about to be asked for, sees it
        }
        failures[partPath] = Failed(message: "The download was cancelled.")
        lock.unlock()
        task?.cancel { data in
            if let data, let url = task?.originalRequest?.url {
                Self.saveResume(data, url: url, partPath: partPath)
            }
        }
    }

    /// How many bytes of `partPath` the system holds: a transfer under way,
    /// or the resume data kept for one.
    func held(partPath: String) -> Int64 {
        lock.lock()
        let task = tasks[partPath]
        lock.unlock()
        if let task { return max(task.countOfBytesReceived, 0) }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: partPath + ".resume")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let n = plist["NSURLSessionResumeBytesReceived"] as? Int64 else { return 0 }
        return max(n, 0)
    }

    /// Stops the transfer into `partPath` and drops what it holds: the file
    /// is no longer wanted. A transfer the system carried on with while the
    /// app was closed, not yet joined, is found and stopped too.
    func discard(partPath: String) {
        lock.lock()
        let task = tasks[partPath]
        if task == nil { cancelledAt[partPath] = Date() }
        failures[partPath] = Failed(message: "The download was cancelled.")
        discarded.insert(partPath)
        lock.unlock()
        task?.cancel()
        Self.dropResume(partPath)
        session.getAllTasks { all in
            all.filter { $0.taskDescription == partPath && $0 !== task }.forEach { $0.cancel() }
        }
    }

    private static func dropResume(_ partPath: String) {
        try? FileManager.default.removeItem(atPath: partPath + ".resume")
        try? FileManager.default.removeItem(atPath: partPath + ".resume-url")
    }

    private func start(url: URL, partPath: String, size: Int64) {
        // A transfer the system is already doing for this file (the app was
        // closed and started again) is joined, not started twice.
        let listed = DispatchSemaphore(value: 0)
        var adopted: URLSessionDownloadTask?
        session.getAllTasks { all in
            adopted = all.compactMap { $0 as? URLSessionDownloadTask }.first { $0.taskDescription == partPath }
            listed.signal()
        }
        listed.wait()
        lock.lock()
        starting.remove(partPath)
        // The transfer being joined finished while it was looked for: its
        // waiters have their answer, and nothing more is needed.
        if waiters[partPath]?.isEmpty ?? true {
            lock.unlock()
            return
        }
        discarded.remove(partPath) // wanted again
        if cancelledAt.removeValue(forKey: partPath) != nil {
            let list = waiters.removeValue(forKey: partPath) ?? []
            failures[partPath] = nil
            lock.unlock()
            adopted?.cancel()
            list.forEach { $0.error = Failed(message: "The download was cancelled."); $0.done.signal() }
            return
        }
        // Only a task still under way, and for this same address, is joined.
        if let a = adopted, !(a.state == .running || a.state == .suspended) || a.originalRequest?.url != url {
            if a.state == .running || a.state == .suspended { a.cancel() }
            adopted = nil
        }
        let task: URLSessionDownloadTask
        if let adopted {
            task = adopted
        } else if let data = Self.resumeData(for: url, partPath: partPath) {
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

    // MARK: - Resume data, kept beside the file with the address it is for

    private static func saveResume(_ data: Data, url: URL, partPath: String) {
        try? data.write(to: URL(fileURLWithPath: partPath + ".resume"))
        try? Data(url.absoluteString.utf8).write(to: URL(fileURLWithPath: partPath + ".resume-url"))
    }

    /// The resume data for this file, if it was kept for this same address;
    /// either way it is used only once.
    private static func resumeData(for url: URL, partPath: String) -> Data? {
        let dataFile = URL(fileURLWithPath: partPath + ".resume")
        let urlFile = URL(fileURLWithPath: partPath + ".resume-url")
        defer {
            try? FileManager.default.removeItem(at: dataFile)
            try? FileManager.default.removeItem(at: urlFile)
        }
        guard let saved = try? String(contentsOf: urlFile, encoding: .utf8), saved == url.absoluteString else { return nil }
        return try? Data(contentsOf: dataFile)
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
                failure = Self.describe(error)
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
        lock.lock()
        let keep = !discarded.contains(part)
        lock.unlock()
        if keep, let data = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, let url = task.originalRequest?.url {
            Self.saveResume(data, url: url, partPath: part)
        }
        lock.lock()
        let ok = arrived.remove(part) != nil
        let result: Error? = ok ? nil : (failures[part] ?? error.map(Self.describe) ?? Failed(message: "The download did not finish."))
        failures[part] = nil
        if tasks[part] === task { tasks[part] = nil }
        // Waiters of a task that is not this one (a newer one) keep waiting.
        let list = tasks[part] == nil ? (waiters.removeValue(forKey: part) ?? []) : []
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
