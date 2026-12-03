import Foundation

/// Serial queue of sessions to transcribe inside the app. The filesystem is
/// the queue: on launch, sessions that were never processed (or whose
/// processing was interrupted) are picked up again. Failures are recorded in
/// the session's state and never block later jobs.
actor ProcessingQueue {
    enum Status: Sendable {
        case idle
        case processing(session: String, queued: Int)
        case failed(session: String)
    }

    private let engine = SpeechEngine()
    private var queue: [URL] = []
    private var draining = false
    private var lastFailure: String?
    private var statusHandler: (@Sendable (Status) -> Void)?

    func setStatusHandler(_ handler: @escaping @Sendable (Status) -> Void) {
        statusHandler = handler
    }

    func enqueue(_ sessionDir: URL) {
        guard Config.transcription().enabled else { return }
        if !queue.contains(sessionDir) { queue.append(sessionDir) }
        drainIfIdle()
    }

    func resumePending(root: URL) {
        guard Config.transcription().enabled else { return }
        let pending = SessionStore.list(root: root).filter {
            $0.status == .new || ($0.status == .failed && $0.state?.error == "interrupted")
        }
        for session in pending.reversed() where !queue.contains(session.dir) {
            queue.append(session.dir)
        }
        if !pending.isEmpty { Log.info("resuming \(pending.count) unprocessed session(s)") }
        drainIfIdle()
    }

    private func drainIfIdle() {
        guard !draining, !queue.isEmpty else { return }
        draining = true
        lastFailure = nil
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let dir = queue.removeFirst()
            let id = dir.lastPathComponent
            statusHandler?(.processing(session: id, queued: queue.count))
            let processor = Processor.configured(engine: engine)
            let session = SessionInfo(id: id, dir: dir, state: SessionStore.readState(dir))
            do {
                let outcome = try await processor.process(session, plan: .auto)
                if let path = outcome.recap ?? outcome.enhanced ?? outcome.transcript {
                    Log.info("ready: \(path.path)")
                    let what = outcome.recap != nil ? "recap" : "transcript"
                    notifyUser(title: "Debrief: \(what) ready", body: path.deletingPathExtension().lastPathComponent)
                }
            } catch {
                Log.error("\(id): processing failed: \(error)")
                lastFailure = id
                notifyUser(title: "Debrief: transcription failed", body: "\(id): \(error)")
            }
        }
        await engine.release()
        statusHandler?(lastFailure.map { .failed(session: $0) } ?? .idle)
        draining = false
        drainIfIdle()
    }
}
