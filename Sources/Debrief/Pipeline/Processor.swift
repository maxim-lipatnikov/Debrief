import AVFoundation
import FluidAudio
import Foundation

/// A pipeline step, named like the layer it produces.
enum Step: String, CaseIterable, Codable, Sendable {
    case transcribe
    case enhance
    case recap
}

/// Which steps to run for a session.
enum Plan: Equatable, Sendable {
    /// Every enabled step that has not finished yet.
    case auto
    /// Every enabled step, even if it already finished.
    case force
    /// Exactly this step, enabled or not.
    case only(Step)
    /// This step and the enabled steps after it.
    case from(Step)

    func steps(enabled: [Step], completed: [Step]) -> [Step] {
        switch self {
        case .auto: return enabled.filter { !completed.contains($0) }
        case .force: return enabled
        case .only(let step): return [step]
        case .from(let step):
            return [step] + enabled.filter { $0.order > step.order }
        }
    }
}

extension Step {
    var order: Int { Step.allCases.firstIndex(of: self)! }
}

/// Runs the pipeline for one recorded session: the local transcript
/// (layer 1), then the optional LLM-enhanced copy (layer 2) and recap
/// (layer 3). Progress and
/// results are kept in the session's state, so an interrupted or failed run
/// resumes from the step that did not finish.
struct Processor: Sendable {
    let engine: SpeechEngine
    var settings: Config.Transcription
    var enhancement = Config.LLMStep()
    var recapping = Config.LLMStep()
    var glossary = Config.Glossary.none

    /// A processor with the current settings from the config file. With
    /// `inRecordingFolders`, every output stays inside its recording's
    /// folder instead of the configured folders (runs against another
    /// recordings root, such as test fixtures).
    static func configured(engine: SpeechEngine, inRecordingFolders: Bool = false) -> Processor {
        var p = Processor(
            engine: engine, settings: Config.transcription(), enhancement: Config.enhancement(),
            recapping: Config.recap(), glossary: Config.glossary())
        if inRecordingFolders {
            p.settings.outputDir = nil
            p.enhancement.outputDir = nil
            p.recapping.outputDir = nil
        }
        return p
    }

    struct Outcome: Sendable {
        var transcript: URL?
        var enhanced: URL?
        var recap: URL?
        var ran: [Step] = []
        /// Enhanced lines where the original was kept.
        var keptOriginal = 0
    }

    enum ProcessError: Error, CustomStringConvertible {
        case busy(String)
        case noAudio(String)
        case noTranscript(String)
        case missingGlossary(URL)

        var description: String {
            switch self {
            case .busy(let id): return "\(id) is already being processed"
            case .noAudio(let id): return "\(id) has no readable audio"
            case .noTranscript(let id):
                return "\(id) has no transcript yet; run `debrief process \(id) --only transcribe`"
            case .missingGlossary(let url): return "glossary \(url.path) does not exist"
            }
        }
    }

    var enabledSteps: [Step] {
        var steps: [Step] = [.transcribe]
        if enhancement.enabled { steps.append(.enhance) }
        if recapping.enabled { steps.append(.recap) }
        return steps
    }

    @discardableResult
    func process(_ session: SessionInfo, plan: Plan = .auto) async throws -> Outcome {
        let previous = session.state
        if let previous, previous.status == .processing, let pid = previous.pid, pid != getpid() {
            throw ProcessError.busy(session.id)
        }
        var completed = previous?.completedSteps ?? []
        var outcome = Outcome(
            transcript: previous?.transcript_path.map { URL(fileURLWithPath: $0) },
            enhanced: previous?.enhanced_path.map { URL(fileURLWithPath: $0) },
            recap: previous?.recap_path.map { URL(fileURLWithPath: $0) }
        )
        let steps = plan.steps(enabled: enabledSteps, completed: completed)
        guard !steps.isEmpty else { return outcome }

        func mark(_ status: ProcessingStatus, step: Step?, error: String? = nil) {
            let state = ProcessingState(
                status: status, step: step?.rawValue, error: error,
                updated_at: ISO8601DateFormatter().string(from: Date()),
                pid: status == .processing ? getpid() : nil,
                transcript_path: outcome.transcript?.path,
                enhanced_path: outcome.enhanced?.path,
                recap_path: outcome.recap?.path,
                completed: completed.map(\.rawValue)
            )
            try? SessionStore.writeState(state, for: session.dir)
        }

        for step in steps {
            // Redoing a step makes everything after it stale.
            completed.removeAll { $0.order >= step.order }
            mark(.processing, step: step)
            do {
                switch step {
                case .transcribe:
                    outcome.transcript = try await transcribe(session)
                    if outcome.enhanced != nil, !steps.contains(.enhance) {
                        Log.info("\(session.id): enhanced transcript is now older than the transcript")
                    }
                case .enhance:
                    let (path, kept) = try await enhance(session)
                    outcome.enhanced = path
                    outcome.keptOriginal = kept
                case .recap:
                    outcome.recap = try await recap(session)
                }
                completed.append(step)
                outcome.ran.append(step)
            } catch {
                mark(.failed, step: step, error: "\(error)")
                throw error
            }
        }
        mark(.done, step: nil)
        return outcome
    }

    // MARK: - transcribe

    private func transcribe(_ session: SessionInfo) async throws -> URL {
        let meta = try Self.readMeta(session.dir)
        let (inputs, captureStatus) = try SessionMeta.readInputs(from: session.dir)

        var micWords: [Word] = []
        var systemWords: [Word] = []
        var systemAudio: [(offsetMs: Int, url: URL)] = []
        for input in inputs {
            let url = session.dir.appendingPathComponent(input.file)
            guard Self.isReadable(url) else {
                Log.warning("\(session.id): skipping unreadable \(input.file)")
                continue
            }
            let words = try await engine.words(in: url, offset: Double(input.offsetMs) / 1000)
            if input.speaker == "me" {
                micWords += words
            } else {
                systemWords += words
                systemAudio.append((input.offsetMs, url))
            }
        }
        guard !micWords.isEmpty || !systemWords.isEmpty || !systemAudio.isEmpty else {
            throw ProcessError.noAudio(session.id)
        }

        var turns: [SpeakerTurn] = []
        if !systemWords.isEmpty {
            if systemAudio.count == 1, systemAudio[0].offsetMs == 0 {
                turns = try await engine.diarize(
                    file: systemAudio[0].url, threshold: settings.diarizationThreshold)
            } else {
                let timeline = try systemTimeline(systemAudio)
                turns = try await engine.diarize(timeline, threshold: settings.diarizationThreshold)
            }
        }

        let transcript = TranscriptBuilder.build(
            micWords: micWords.sorted { $0.start < $1.start },
            systemWords: systemWords.sorted { $0.start < $1.start },
            turns: turns, meLabel: settings.meLabel, asrModel: SpeechEngine.asrModel
        )
        try Self.writeJSON(transcript, to: Self.transcriptJSON(session.dir))
        let context = Self.context(session, meta: meta, captureStatus: captureStatus?.rawValue)
        let path = transcriptMarkdown(session, start: context.start)
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(TranscriptWriter.render(transcript, context: context).utf8).write(to: path, options: .atomic)
        return path
    }

    // MARK: - enhance

    private func enhance(_ session: SessionInfo) async throws -> (URL, Int) {
        let source = Self.transcriptJSON(session.dir)
        guard let data = try? Data(contentsOf: source) else { throw ProcessError.noTranscript(session.id) }
        let transcript = try JSONDecoder().decode(Transcript.self, from: data)
        let enhancer = Enhancer(
            llm: try llm(enhancement), modelName: enhancement.label, glossary: try glossaryText(),
            style: Prompts.load("enhance"))
        let result = try await enhancer.enhance(transcript)
        if result.keptOriginal > 0 {
            Log.info("enhance: kept the original for \(result.keptOriginal) line(s)")
        }
        if !result.names.isEmpty {
            Log.info("enhance: named \(result.names.keys.sorted().map { "\($0) → \(result.names[$0]!)" }.joined(separator: ", "))")
        }

        try Self.writeJSON(
            result.transcript, to: SessionStore.workDir(session.dir).appendingPathComponent("transcript.enhanced.json"))
        let meta = try? Self.readMeta(session.dir)
        let capture: TrackStatus? = (try? SessionMeta.readInputs(from: session.dir))?.captureStatus
        let context = Self.context(session, meta: meta ?? nil, captureStatus: capture?.rawValue)
        let base = transcriptMarkdown(session, start: context.start)
        let dir = enhancement.outputDir ?? base.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(Self.enhancedName(for: base))
        try Data(TranscriptWriter.render(result.transcript, context: context).utf8).write(to: path, options: .atomic)
        return (path, result.keptOriginal)
    }

    // MARK: - recap

    private func recap(_ session: SessionInfo) async throws -> URL {
        let work = SessionStore.workDir(session.dir)
        let enhanced = work.appendingPathComponent("transcript.enhanced.json")
        let source = FileManager.default.fileExists(atPath: enhanced.path) ? enhanced : Self.transcriptJSON(session.dir)
        guard let data = try? Data(contentsOf: source) else { throw ProcessError.noTranscript(session.id) }
        let transcript = try JSONDecoder().decode(Transcript.self, from: data)

        let recapper = Recapper(
            llm: try llm(recapping), instructions: Prompts.load("recap"), glossary: try glossaryText())
        let body = try await recapper.recap(transcript)

        let meta = try? Self.readMeta(session.dir)
        let context = Self.context(session, meta: meta ?? nil, captureStatus: nil)
        let base = transcriptMarkdown(session, start: context.start)
        let dir = recapping.outputDir ?? base.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(Self.siblingName(for: base, suffix: "recap"))
        let transcriptName = source == enhanced
            ? Self.enhancedName(for: base) : base.lastPathComponent
        let text = TranscriptWriter.renderRecap(
            body, transcript: transcript, context: context, model: recapping.label,
            transcriptName: transcriptName)
        try Data(text.utf8).write(to: path, options: .atomic)
        return path
    }

    private func llm(_ step: Config.LLMStep) throws -> any LLMBackend {
        try LLM.backend(for: try ModelSpec(parsing: step.model), effort: step.effort)
    }

    private func glossaryText() throws -> String? {
        switch glossary {
        case .none: return nil
        case .missing(let url): throw ProcessError.missingGlossary(url)
        case .file(let url): return try String(contentsOf: url, encoding: .utf8)
        }
    }

    /// Where the transcript Markdown goes, derived from the settings rather
    /// than a stored path, so a moved session never writes to its old place.
    func transcriptMarkdown(_ session: SessionInfo, start: Date) -> URL {
        if let dir = settings.outputDir {
            return dir.appendingPathComponent(TranscriptWriter.fileName(for: start))
        }
        return session.dir.appendingPathComponent("transcript.md")
    }

    /// "2026-12-03 09-59.md" → "2026-12-03 09-59 (enhanced).md".
    static func enhancedName(for transcript: URL) -> String {
        siblingName(for: transcript, suffix: "enhanced")
    }

    /// "2026-12-03 09-59.md" + "recap" → "2026-12-03 09-59 (recap).md".
    static func siblingName(for transcript: URL, suffix: String) -> String {
        transcript.deletingPathExtension().lastPathComponent + " (\(suffix)).md"
    }

    static func transcriptJSON(_ session: URL) -> URL {
        SessionStore.workDir(session).appendingPathComponent("transcript.json")
    }

    private static func context(_ session: SessionInfo, meta: SessionMeta?, captureStatus: String?)
        -> TranscriptWriter.Context
    {
        TranscriptWriter.Context(
            sessionId: session.id, sessionDir: session.dir,
            start: startDate(id: session.id, meta: meta),
            durationSeconds: meta?.duration_seconds ?? 0, captureStatus: captureStatus
        )
    }

    private static func writeJSON(_ transcript: Transcript, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(transcript).write(to: url, options: .atomic)
    }

    /// The system track's segments laid onto one 16 kHz buffer at their
    /// session offsets, so diarization sees one consistent timeline and
    /// speaker ids stay stable across a capture recovery.
    private func systemTimeline(_ segments: [(offsetMs: Int, url: URL)]) throws -> [Float] {
        let rate = SpeechEngine.sampleRate
        var timeline: [Float] = []
        for segment in segments.sorted(by: { $0.offsetMs < $1.offsetMs }) {
            let samples = try engine.samples(of: segment.url)
            let start = segment.offsetMs * rate / 1000
            if timeline.count < start {
                timeline += [Float](repeating: 0, count: start - timeline.count)
            }
            let overlap = timeline.count - start
            timeline += overlap > 0 ? Array(samples.dropFirst(overlap)) : samples
        }
        return timeline
    }

    private static func readMeta(_ dir: URL) throws -> SessionMeta? {
        let data = try Data(contentsOf: dir.appendingPathComponent("meta.json"))
        return try? JSONDecoder().decode(SessionMeta.self, from: data)
    }

    /// Session folders are named yyyy.MM.dd-HHmm in local time.
    static func startDate(id: String, meta: SessionMeta?) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy.MM.dd-HHmm"
        if let date = f.date(from: id) { return date }
        if let started = meta?.started, let date = ISO8601DateFormatter().date(from: started) {
            return date
        }
        return Date()
    }

    /// An empty track (recorder died before its first buffer) makes
    /// AVFoundation raise an Objective-C exception that Swift cannot catch,
    /// so check it can be opened and has frames before decoding.
    private static func isReadable(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
            let file = try? AVAudioFile(forReading: url)
        else { return false }
        return file.length > 0
    }
}
