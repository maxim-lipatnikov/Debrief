import Foundation

/// Serial queue of sessions to transcribe inside the app. The filesystem is
/// the queue: on launch, sessions that were never processed (or whose
/// processing was interrupted) are picked up again. Failures are recorded in
/// the session's state and never block later jobs.
actor ProcessingQueue {
    enum Status: Sendable, Equatable {
        case idle
        /// `since`: when this step started; `queued`: recordings waiting after it.
        case processing(session: String, step: Step, since: Date, queued: Int)
        /// The last failure of a run, with a short reason.
        case failed(session: String, step: Step?, reason: String)
        /// The last recording of a run was processed; `took`: its total time.
        case done(session: String, took: TimeInterval)
    }

    private let engine = SpeechEngine()
    private var queue: [(dir: URL, plan: Plan)] = []
    private var draining = false
    private var lastFailure: Status?
    private var lastDone: Status?
    private var current: (session: String, step: Step, since: Date)?
    private var running: String?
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
        if current != nil { emit() }
        drainIfIdle()
    }

    private func stepStarted(_ session: String, _ step: Step) {
        // A late report from a session that already finished is dropped.
        guard running == session else { return }
        current = (session, step, Date())
        emit()
    }

    private func emit() {
        guard let current else { return }
        statusHandler?(.processing(session: current.session, step: current.step, since: current.since, queued: queue.count))
    }

    /// The first line of an error, capitalized and short enough for the menu.
    static func reason(_ error: Error) -> String { reason("\(error)") }

    static func reason(_ text: String) -> String {
        var line = text.split(separator: "\n").first.map(String.init) ?? text
        line = line.prefix(1).uppercased() + line.dropFirst()
        return line.count > 60 ? line.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : line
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
        lastDone = nil
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let (dir, plan) = queue.removeFirst()
            let id = dir.lastPathComponent
            running = id
            defer { running = nil; current = nil }
            let processor = Processor.configured(engine: engine)
            let session = SessionInfo(id: id, dir: dir, state: SessionStore.readState(dir))
            let started = Date()
            do {
                let outcome = try await processor.process(session, plan: plan) { step in
                    Task { await self.stepStarted(id, step) }
                }
                if let path = outcome.recap ?? outcome.enhanced ?? outcome.transcript {
                    Log.info("ready: \(path.path)")
                    let what =
                        outcome.recap != nil ? "Recap" : outcome.enhanced != nil ? "Enhanced transcript" : "Transcript"
                    let title = SessionStore.readState(dir)?.fields?["title"].flatMap { $0.isEmpty ? nil : $0 }
                    notifyUser(
                        title: "\(what) ready", body: StatusText.date(id) + (title.map { " · " + $0 } ?? ""),
                        open: path)
                }
                lastDone = .done(session: id, took: Date().timeIntervalSince(started))
            } catch {
                Log.error("\(id): processing failed: \(error)")
                let step = SessionStore.readState(dir)?.step.flatMap(Step.init(rawValue:))
                lastFailure = .failed(session: id, step: step, reason: Self.reason(error))
                notifyUser(
                    title: "\(StatusText.failed(step))", body: "\(StatusText.date(id)): \(Self.reason(error))",
                    open: dir)
            }
        }
        await engine.release()
        current = nil
        // A failure outranks a success in the same run.
        statusHandler?(lastFailure ?? lastDone ?? .idle)
        draining = false
        drainIfIdle()
    }
}
