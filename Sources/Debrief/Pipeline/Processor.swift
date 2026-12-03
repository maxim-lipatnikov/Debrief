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
    var fileName = FileName(FileName.defaultTemplate)

    /// A processor with the current settings from the config file. With
    /// `inRecordingFolders`, every output stays inside its recording's
    /// folder instead of the configured folders (runs against another
    /// recordings root, such as test fixtures).
    static func configured(engine: SpeechEngine, inRecordingFolders: Bool = false) -> Processor {
        var p = Processor(
            engine: engine, settings: Config.transcription(), enhancement: Config.enhancement(),
            recapping: Config.recap(), glossary: Config.glossary(), fileName: Config.fileName())
        if inRecordingFolders {
            p.settings.outputDir = nil
            p.enhancement.outputDir = nil
            p.recapping.outputDir = nil
        }
        return p
    }

    struct Outcome: Sendable {
        /// File name shared by the session's Markdown files, without suffix and extension.
        var name: String?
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
            name: previous?.name,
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
                name: outcome.name,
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
                    try await transcribe(session)
                    // With model-filled fields in the file name, the Markdown waits
                    // for enhance, so files are written once under their final name.
                    if fileName.fields.isEmpty || !steps.contains(.enhance) {
                        try writeTranscript(session, values: storedFields(session), outcome: &outcome)
                    }
                    if outcome.enhanced != nil, !steps.contains(.enhance) {
                        Log.info("\(session.id): enhanced transcript is now older than the transcript")
                    }
                case .enhance:
                    let (fields, kept) = try await enhance(session)
                    try writeTranscript(session, values: fields, outcome: &outcome)
                    try writeEnhanced(session, outcome: &outcome)
                    outcome.keptOriginal = kept
                case .recap:
                    try await recap(session, outcome: &outcome)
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

    private func transcribe(_ session: SessionInfo) async throws {
        let (inputs, _) = try SessionMeta.readInputs(from: session.dir)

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
    }

    // MARK: - enhance

    /// Corrects the transcript; returns the file name fields and how many
    /// lines kept their original text.
    private func enhance(_ session: SessionInfo) async throws -> ([String: String], Int) {
        let transcript = try Self.readTranscript(Self.transcriptJSON(session.dir), id: session.id)
        let enhancer = Enhancer(
            llm: try llm(enhancement), modelName: enhancement.label, glossary: try glossaryText(),
            style: Prompts.load("enhance"), fields: fileName.fields)
        let result = try await enhancer.enhance(transcript)
        if result.keptOriginal > 0 {
            Log.info("enhance: kept the original for \(result.keptOriginal) line(s)")
        }
        if !result.names.isEmpty {
            Log.info("enhance: named \(result.names.keys.sorted().map { "\($0) → \(result.names[$0]!)" }.joined(separator: ", "))")
        }
        try Self.writeJSON(result.transcript, to: Self.enhancedJSON(session.dir))
        return (result.fields, result.keptOriginal)
    }

    // MARK: - recap

    private func recap(_ session: SessionInfo, outcome: inout Outcome) async throws {
        let enhanced = Self.enhancedJSON(session.dir)
        let hasEnhanced = FileManager.default.fileExists(atPath: enhanced.path)
        let transcript = try Self.readTranscript(
            hasEnhanced ? enhanced : Self.transcriptJSON(session.dir), id: session.id)

        let recapper = Recapper(
            llm: try llm(recapping), instructions: Prompts.load("recap"), glossary: try glossaryText())
        let body = try await recapper.recap(transcript)

        let context = Self.context(session)
        let name = outcome.name ?? uniqueName(session, values: storedFields(session), outcome: outcome)
        outcome.name = name
        let path = recapDir(session).appendingPathComponent("\(name) (recap).md")
        let text = TranscriptWriter.renderRecap(
            body, transcript: transcript, context: context, model: recapping.label,
            transcriptName: hasEnhanced ? "\(name) (enhanced)" : name)
        try Self.write(text, to: path)
        Self.removeIfMoved(outcome.recap, now: path)
        outcome.recap = path
    }

    // MARK: - Markdown files

    /// Writes the raw transcript under the name the template gives for
    /// `values`. A changed name moves the session's other files with it, so
    /// a re-run never leaves copies under an old name.
    private func writeTranscript(_ session: SessionInfo, values: [String: String], outcome: inout Outcome) throws {
        let transcript = try Self.readTranscript(Self.transcriptJSON(session.dir), id: session.id)
        let name = uniqueName(session, values: values, outcome: outcome)
        let path = transcriptDir(session).appendingPathComponent("\(name).md")
        var context = Self.context(session)
        context.fields = values
        try Self.write(TranscriptWriter.render(transcript, context: context), to: path)
        Self.removeIfMoved(outcome.transcript, now: path)
        outcome.transcript = path
        if outcome.name != name, let old = outcome.recap, FileManager.default.fileExists(atPath: old.path) {
            let moved = recapDir(session).appendingPathComponent("\(name) (recap).md")
            try? FileManager.default.moveItem(at: old, to: moved)
            outcome.recap = moved
        }
        outcome.name = name
    }

    private func writeEnhanced(_ session: SessionInfo, outcome: inout Outcome) throws {
        let transcript = try Self.readTranscript(Self.enhancedJSON(session.dir), id: session.id)
        let name = outcome.name ?? uniqueName(session, values: transcript.fields ?? [:], outcome: outcome)
        let path = enhancedDir(session).appendingPathComponent("\(name) (enhanced).md")
        var context = Self.context(session)
        context.fields = transcript.fields ?? [:]
        try Self.write(TranscriptWriter.render(transcript, context: context), to: path)
        Self.removeIfMoved(outcome.enhanced, now: path)
        outcome.enhanced = path
        outcome.name = name
    }

    /// The template's name, with " 2", " 3"... when another meeting already
    /// has a file by that name. The session's own files never count.
    func uniqueName(_ session: SessionInfo, values: [String: String], outcome: Outcome) -> String {
        let base = fileName.render(start: Self.context(session).start, values: values)
        let own = Set([outcome.transcript, outcome.enhanced, outcome.recap].compactMap { $0?.standardizedFileURL.path })
        func taken(_ name: String) -> Bool {
            [
                transcriptDir(session).appendingPathComponent("\(name).md"),
                enhancedDir(session).appendingPathComponent("\(name) (enhanced).md"),
                recapDir(session).appendingPathComponent("\(name) (recap).md"),
            ].contains { url in
                FileManager.default.fileExists(atPath: url.path) && !own.contains(url.standardizedFileURL.path)
            }
        }
        var name = base
        var n = 2
        while taken(name) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    /// File name fields from the last enhance, if any.
    private func storedFields(_ session: SessionInfo) -> [String: String] {
        (try? Self.readTranscript(Self.enhancedJSON(session.dir), id: session.id))?.fields ?? [:]
    }

    // Folders come from the settings rather than stored paths, so a moved
    // session never writes to its old place.
    func transcriptDir(_ session: SessionInfo) -> URL { settings.outputDir ?? session.dir }
    func enhancedDir(_ session: SessionInfo) -> URL { enhancement.outputDir ?? transcriptDir(session) }
    func recapDir(_ session: SessionInfo) -> URL { recapping.outputDir ?? transcriptDir(session) }

    private static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func removeIfMoved(_ old: URL?, now: URL) {
        guard let old, old.standardizedFileURL != now.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: old)
    }

    private static func readTranscript(_ url: URL, id: String) throws -> Transcript {
        guard let data = try? Data(contentsOf: url) else { throw ProcessError.noTranscript(id) }
        return try JSONDecoder().decode(Transcript.self, from: data)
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

    static func transcriptJSON(_ session: URL) -> URL {
        SessionStore.workDir(session).appendingPathComponent("transcript.json")
    }

    static func enhancedJSON(_ session: URL) -> URL {
        SessionStore.workDir(session).appendingPathComponent("transcript.enhanced.json")
    }

    private static func context(_ session: SessionInfo) -> TranscriptWriter.Context {
        let meta = (try? readMeta(session.dir)) ?? nil
        let capture = (try? SessionMeta.readInputs(from: session.dir))?.captureStatus
        return context(session, meta: meta, captureStatus: capture?.rawValue)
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
