// YtDlp.swift — yt-dlp, launched directly with an argument array (no shell, no quoting; see GOTCHAS).
// (Split out of main.swift; see MAP.md.)

import Cocoa

// MARK: - yt-dlp (launched directly with an argument array — no shell, no quoting; see GOTCHAS)
// ----------------------------------------------------------------------------
enum YtDlp {
    static var path: String? { MediaTools.bundled.executable("yt-dlp")?.path }
    static func process(_ args: [String]) -> Process? { MediaTools.bundled.process(args) }
    // Run to completion off-main; completes on main with stdout, or nil on launch failure / non-zero exit.
    static func capture(_ args: [String], completion: @escaping (Data?) -> Void) {
        DispatchQueue.global().async {
            var out: Data? = nil
            if let p = process(args) {
                let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    if p.terminationStatus == 0, !data.isEmpty { out = data }
                } catch {}
            }
            DispatchQueue.main.async { completion(out) }
        }
    }
    // Bundled helpers are immutable. Replace Watch to update the tested helper set.
}
// A running yt-dlp call its caller can abandon (a newer search, Back). Cancelling stops the process.
final class YtDlpTask {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        if p?.isRunning == true { p?.terminate() }
    }
    fileprivate func launch(_ p: Process) throws -> Bool {   // cancellation and launch share the lock
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        process = p
        try p.run()
        return true
    }
}
extension YtDlp {
    static let timedOutError = "yt-dlp timed out"
    static let notFoundError = "Watch’s bundled media tools are missing or incomplete. Replace Watch with a fresh copy."
    // Like capture, but also reports yt-dlp's last ERROR line so browse screens can say why they failed.
    // `timeout` stops a call that hangs (the error is then `timedOutError`); the returned task cancels it.
    @discardableResult
    static func captureWithError(_ args: [String], timeout: TimeInterval? = nil, completion: @escaping (Data?, String) -> Void) -> YtDlpTask {
        let task = YtDlpTask()
        DispatchQueue.global().async {
            var out: Data? = nil, errText = ""
            if let p = process(args) {
                let pipe = Pipe(), errPipe = Pipe()
                p.standardOutput = pipe; p.standardError = errPipe
                let lock = NSLock(); var errData = Data(), timedOut = false
                errPipe.fileHandleForReading.readabilityHandler = { h in   // drained live so a chatty stderr can't block stdout
                    let chunk = h.availableData
                    guard !chunk.isEmpty else { h.readabilityHandler = nil; return }
                    lock.lock(); errData.append(chunk); lock.unlock()
                }
                do {
                    guard try task.launch(p) else { throw CocoaError(.userCancelled) }
                    if let t = timeout {
                        DispatchQueue.global().asyncAfter(deadline: .now() + t) {
                            guard p.isRunning else { return }
                            lock.lock(); timedOut = true; lock.unlock()
                            p.terminate()
                        }
                    }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    lock.lock(); let e = String(decoding: errData, as: UTF8.self); let late = timedOut; lock.unlock()
                    errText = e.split(separator: "\n").last(where: { $0.hasPrefix("ERROR") }).map(String.init) ?? ""
                    if late { errText = timedOutError }
                    else if p.terminationStatus == 0, !data.isEmpty { out = data }
                    else if errText.isEmpty { errText = task.isCancelled ? "Cancelled" : "yt-dlp exited with \(p.terminationStatus)" }
                } catch {
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    errText = task.isCancelled ? "Cancelled" : error.localizedDescription
                }
            } else { errText = notFoundError }
            DispatchQueue.main.async { completion(out, errText) }
        }
        return task
    }
}

// ----------------------------------------------------------------------------
