import Foundation

/// Optional user config at ~/.config/debrief/config.json:
///
///     {
///       "recordings_dir": "~/Recordings",
///       "mic_voice_processing": true,
///       "transcription": {
///         "enabled": true,
///         "output_dir": "~/Notes/Transcripts",
///         "me_label": "Alex",
///         "language": null,
///         "diarization_threshold": 0.6
///       }
///     }
///
/// Resolution order for the recordings root: --out flag > config file >
/// ~/Recordings.
enum Config {
    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/debrief/config.json")

    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Recordings", isDirectory: true)

    /// The configured recordings root, or nil if no config file / no key.
    static func recordingsDir() -> URL? {
        guard let dir = load()?["recordings_dir"] as? String, !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Apple voice processing (acoustic echo cancellation) on the mic, so
    /// speaker playback doesn't bleed into the mic track. Default off: the
    /// live voice unit ducks all other playback, and on headphones there is
    /// no echo to cancel. Set true when taking calls on the speakers.
    static func micVoiceProcessing() -> Bool {
        load()?["mic_voice_processing"] as? Bool ?? false
    }

    /// Settings for the local transcript (layer 1).
    struct Transcription: Sendable {
        /// Transcribe automatically when a recording stops.
        var enabled = true
        /// Where transcript Markdown goes; nil means the session folder.
        var outputDir: URL?
        /// How the microphone speaker is labeled.
        var meLabel = "Me"
        /// Optional ASR language hint (e.g. "ru"). It filters tokens by script,
        /// so leave it unset for meetings that mix languages.
        var language: String?
        /// Speaker clustering threshold for diarization (distance between voice
        /// embeddings): higher merges more voices into one speaker.
        var diarizationThreshold = 0.6
    }

    static func transcription() -> Transcription {
        var t = Transcription()
        guard let dict = load()?["transcription"] as? [String: Any] else { return t }
        if let v = dict["enabled"] as? Bool { t.enabled = v }
        if let v = dict["output_dir"] as? String, !v.isEmpty {
            t.outputDir = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let v = dict["me_label"] as? String, !v.isEmpty { t.meLabel = v }
        if let v = dict["language"] as? String, !v.isEmpty { t.language = v }
        if let v = dict["diarization_threshold"] as? Double { t.diarizationThreshold = v }
        return t
    }

    /// Parse the config file. A malformed config is reported rather than
    /// silently ignored: recordings landing in an unexpected place is worse
    /// than a warning.
    private static func load() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        guard
            let data = try? Data(contentsOf: path),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            Log.warning("\(path.path) is not valid JSON, ignoring config")
            return nil
        }
        return json
    }

    /// Resolve the recordings root from an optional CLI override.
    static func resolveRoot(cliOverride: String?) -> URL {
        if let cliOverride {
            return URL(
                fileURLWithPath: (cliOverride as NSString).expandingTildeInPath,
                isDirectory: true
            )
        }
        return recordingsDir() ?? defaultRoot
    }
}
