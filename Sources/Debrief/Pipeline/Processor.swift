import AVFoundation
import FluidAudio
import Foundation

/// Turns one recorded session into a local transcript (layer 1):
/// recognize both tracks, diarize the system track, merge, write.
struct Processor: Sendable {
    let engine: SpeechEngine
    let settings: Config.Transcription

    enum ProcessError: Error, CustomStringConvertible {
        case busy(String)
        case noAudio(String)

        var description: String {
            switch self {
            case .busy(let id): return "\(id) is already being processed"
            case .noAudio(let id): return "\(id) has no readable audio"
            }
        }
    }

    /// Process a session unless it is already done (pass `force` to redo).
    /// Returns the Markdown transcript path.
    @discardableResult
    func process(_ session: SessionInfo, force: Bool = false) async throws -> URL {
        if let state = session.state {
            if state.status == .processing, let pid = state.pid, pid != getpid() {
                throw ProcessError.busy(session.id)
            }
            if state.status == .done, !force, let path = state.transcript_path {
                return URL(fileURLWithPath: path)
            }
        }

        var step = "load"
        func mark(_ status: ProcessingStatus, error: String? = nil, path: URL? = nil) {
            let state = ProcessingState(
                status: status, step: status == .done ? nil : step, error: error,
                updated_at: ISO8601DateFormatter().string(from: Date()),
                pid: status == .processing ? getpid() : nil,
                transcript_path: path?.path
            )
            try? SessionStore.writeState(state, for: session.dir)
        }

        mark(.processing)
        do {
            let meta = try Self.readMeta(session.dir)
            let (inputs, captureStatus) = try SessionMeta.readInputs(from: session.dir)
            let language = settings.language.flatMap { Language(rawValue: $0) }

            step = "asr"
            mark(.processing)
            var micWords: [Word] = []
            var systemWords: [Word] = []
            var systemAudio: [(offsetMs: Int, url: URL)] = []
            for input in inputs {
                let url = session.dir.appendingPathComponent(input.file)
                guard Self.isReadable(url) else {
                    Log.warning("\(session.id): skipping unreadable \(input.file)")
                    continue
                }
                let words = try await engine.words(
                    in: url, offset: Double(input.offsetMs) / 1000, language: language)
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

            step = "diarize"
            mark(.processing)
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

            step = "write"
            mark(.processing)
            let transcript = TranscriptBuilder.build(
                micWords: micWords.sorted { $0.start < $1.start },
                systemWords: systemWords.sorted { $0.start < $1.start },
                turns: turns, meLabel: settings.meLabel, asrModel: SpeechEngine.asrModel
            )
            let path = try write(
                transcript, session: session, meta: meta, captureStatus: captureStatus?.rawValue)

            mark(.done, path: path)
            return path
        } catch {
            mark(.failed, error: "\(error)")
            throw error
        }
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

    private func write(
        _ transcript: Transcript, session: SessionInfo, meta: SessionMeta?, captureStatus: String?
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let work = SessionStore.workDir(session.dir)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try encoder.encode(transcript)
            .write(to: work.appendingPathComponent("transcript.json"), options: .atomic)

        let start = Self.startDate(id: session.id, meta: meta)
        let context = TranscriptWriter.Context(
            sessionId: session.id, sessionDir: session.dir, start: start,
            durationSeconds: meta?.duration_seconds ?? 0, captureStatus: captureStatus
        )
        let markdown = TranscriptWriter.render(transcript, context: context)
        let path: URL
        if let dir = settings.outputDir {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            path = dir.appendingPathComponent(TranscriptWriter.fileName(for: start))
        } else {
            path = session.dir.appendingPathComponent("transcript.md")
        }
        try Data(markdown.utf8).write(to: path, options: .atomic)
        return path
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
