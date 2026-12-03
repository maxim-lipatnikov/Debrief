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
    private var queue: [(dir: URL, plan: Plan)] = []
    private var draining = false
    private var lastFailure: String?
    private var statusHandler: (@Sendable (Status) -> Void)?

    func setStatusHandler(_ handler: @escaping @Sendable (Status) -> Void) {
        statusHandler = handler
    }

    /// A finished recording (`manual` false) is processed only when
    /// transcription is on; a request from the menu always is.
    func enqueue(_ sessionDir: URL, plan: Plan = .auto, manual: Bool = false) {
        guard manual || Config.transcription().enabled else { return }
        // Already waiting: the newer request decides what to run.
        if let i = queue.firstIndex(where: { $0.dir == sessionDir }) {
            if manual { queue[i].plan = plan }
        } else {
            queue.append((sessionDir, plan))
        }
        drainIfIdle()
    }

    func resumePending(root: URL) {
        guard Config.transcription().enabled else { return }
        let pending = SessionStore.list(root: root).filter {
            $0.status == .new || ($0.status == .failed && $0.state?.error == "interrupted")
        }
        for session in pending.reversed() where !queue.contains(where: { $0.dir == session.dir }) {
            queue.append((session.dir, .auto))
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
            let (dir, plan) = queue.removeFirst()
            let id = dir.lastPathComponent
            statusHandler?(.processing(session: id, queued: queue.count))
            let processor = Processor.configured(engine: engine)
            let session = SessionInfo(id: id, dir: dir, state: SessionStore.readState(dir))
            do {
                let outcome = try await processor.process(session, plan: plan)
                if let path = outcome.recap ?? outcome.enhanced ?? outcome.transcript {
                    Log.info("ready: \(path.path)")
                    let what = outcome.recap != nil ? "recap" : "transcript"
                    notifyUser(title: "Debrief: \(what) ready", body: path.deletingPathExtension().lastPathComponent)
                }
            } catch {
                Log.error("\(id): processing failed: \(error)")
                lastFailure = id
                notifyUser(title: "Debrief: processing failed", body: "\(id): \(error)")
            }
        }
        await engine.release()
        statusHandler?(lastFailure.map { .failed(session: $0) } ?? .idle)
        draining = false
        drainIfIdle()
    }
}
