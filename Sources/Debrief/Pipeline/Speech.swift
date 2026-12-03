import FluidAudio
import Foundation

/// On-device speech: Parakeet TDT v3 recognition and offline speaker
/// diarization, both via FluidAudio (Core ML). Models download once into
/// FluidAudio's cache and load lazily; `release()` frees them when the queue
/// drains, so the app does not idle holding model weights.
actor SpeechEngine {
    static let asrModel = "parakeet-tdt-0.6b-v3"
    static let sampleRate = 16_000

    private var asr: AsrManager?

    /// Recognize one audio file; word times are shifted by `offset` seconds
    /// onto the session clock. No language hint: Parakeet v3 detects the
    /// language itself, and FluidAudio's hint filters tokens by script, which
    /// mangles English terms in non-Latin-script meetings.
    func words(in url: URL, offset: Double) async throws -> [Word] {
        let asr = try await preparedASR()
        var state = try TdtDecoderState()
        let result = try await asr.transcribe(url, decoderState: &state)
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime + offset, end: $0.endTime + offset)
        }
    }

    /// Diarize an audio file directly (disk-backed, low memory).
    func diarize(file url: URL, threshold: Double) async throws -> [SpeakerTurn] {
        let manager = OfflineDiarizerManager(
            config: OfflineDiarizerConfig(clusteringThreshold: threshold))
        try await manager.prepareModels()
        let result = try await manager.process(url)
        return result.segments.map {
            SpeakerTurn(
                speaker: $0.speakerId,
                start: Double($0.startTimeSeconds),
                end: Double($0.endTimeSeconds)
            )
        }
    }

    /// Diarize mono 16 kHz samples. Speaker ids are opaque and only
    /// consistent within one call.
    func diarize(_ samples: [Float], threshold: Double) async throws -> [SpeakerTurn] {
        let manager = OfflineDiarizerManager(
            config: OfflineDiarizerConfig(clusteringThreshold: threshold))
        try await manager.prepareModels()
        let result = try await manager.process(audio: samples)
        return result.segments.map {
            SpeakerTurn(
                speaker: $0.speakerId,
                start: Double($0.startTimeSeconds),
                end: Double($0.endTimeSeconds)
            )
        }
    }

    /// Decode an audio file to mono 16 kHz samples.
    nonisolated func samples(of url: URL) throws -> [Float] {
        try AudioConverter().resampleAudioFile(url)
    }

    func release() async {
        await asr?.cleanup()
        asr = nil
    }

    private func preparedASR() async throws -> AsrManager {
        if let asr { return asr }
        let models = try await AsrModels.downloadAndLoad(version: .v3)
        let manager = AsrManager()
        try await manager.loadModels(models)
        asr = manager
        return manager
    }

    static var modelsDownloaded: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }
}
