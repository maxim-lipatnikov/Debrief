import Foundation

/// Renders a transcript as Markdown with YAML front matter, readable by people
/// and easy for agents to locate and parse.
enum TranscriptWriter {
    struct Context: Sendable {
        let sessionId: String
        let sessionDir: URL
        let start: Date
        let durationSeconds: Int
        let captureStatus: String?
        /// `file_name` fields from the model, shown in the front matter.
        var fields: [String: String] = [:]
    }

    static func render(_ transcript: Transcript, context: Context) -> String {
        let labels = speakerOrder(transcript).map { transcript.speakers[$0] ?? $0 }
        var lines = [
            "---",
            "date: \(stamp(context.start, "yyyy-MM-dd"))",
            "time: \"\(stamp(context.start, "HH:mm"))\"",
            "duration: \"\(clock(context.durationSeconds * 1000))\"",
            "speakers:",
        ]
        lines += labels.map { "  - \(yamlString($0))" }
        lines += context.fields.keys.sorted().map { "\($0): \(yamlString(context.fields[$0]!))" }
        lines += [
            "recording: \(yamlString(context.sessionDir.path))",
            "asr: \(transcript.asr_model)",
        ]
        if let model = transcript.enhanced_by {
            lines.append("enhanced: \(model)")
        }
        if let status = context.captureStatus, status != "complete" {
            lines.append("capture: \(status)")
        }
        lines += ["---", ""]
        for u in transcript.utterances {
            let who = transcript.speakers[u.speaker] ?? u.speaker
            lines.append("**\(who)** [\(clock(u.start_ms))]: \(u.text)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The recap with front matter pointing back at its transcript.
    static func renderRecap(
        _ body: String, transcript: Transcript, context: Context, model: String, transcriptName: String,
        fields: [String: String] = [:]
    ) -> String {
        let labels = speakerOrder(transcript).map { transcript.speakers[$0] ?? $0 }
        var lines = [
            "---",
            "date: \(stamp(context.start, "yyyy-MM-dd"))",
            "time: \"\(stamp(context.start, "HH:mm"))\"",
            "duration: \"\(clock(context.durationSeconds * 1000))\"",
            "speakers:",
        ]
        lines += labels.map { "  - \(yamlString($0))" }
        lines += fields.keys.sorted().map { "\($0): \(yamlString(fields[$0]!))" }
        lines += [
            "transcript: \(yamlString("[[" + transcriptName.replacingOccurrences(of: ".md", with: "") + "]]"))",
            "recap: \(model)",
            "---", "", body, "",
        ]
        return lines.joined(separator: "\n")
    }

    /// Speaker ids in order of first appearance.
    static func speakerOrder(_ transcript: Transcript) -> [String] {
        var seen: [String] = []
        for u in transcript.utterances where !seen.contains(u.speaker) { seen.append(u.speaker) }
        return seen
    }

    static func clock(_ ms: Int) -> String {
        let total = ms / 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    private static func stamp(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: date)
    }

    private static func yamlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
