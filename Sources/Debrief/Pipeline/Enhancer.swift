import Foundation

/// Layer 2: an LLM edit of the local transcript into readable text. Lines in
/// a row from one speaker become one paragraph; one model call then fixes
/// misrecognized words and broken sentences, drops filler sounds, and names
/// the remote speakers when the conversation makes it clear who they are.
///
/// The system prompt has three parts: a fixed protocol (input and output
/// format, what must never change), the editable style instructions
/// (`Prompts`, default or the user's copy) and the user's context.
///
/// The raw transcript is never changed. Every edited paragraph is checked
/// against its original: a missing one, or one whose length changed too much
/// (a sign of summarizing or inventing), keeps the original text.
struct Enhancer: Sendable {
    let llm: any LLMBackend
    let modelName: String
    /// Free-form Markdown about people, roles and vocabulary.
    let context: String?
    /// How to edit and how to write names; see `Prompts.enhanceDefault`.
    var style: String = Prompts.enhanceDefault
    /// `file_name` fields for the model to fill, e.g. ["title"].
    var fields: [String] = []
    /// What each field means (`FileName.defaultNotes`).
    var fieldNotes: [String: String] = [:]
    /// Paragraphs from one speaker stop growing past this length, so
    /// timestamps stay useful for finding a moment in a long monologue.
    var maxParagraphMs = 180_000

    struct Result: Sendable {
        let transcript: Transcript
        /// Lines where the correction was rejected and the original kept.
        let keptOriginal: Int
        /// Speaker id → name found by the model.
        let names: [String: String]
        /// Values for `fields`; empty or missing ones left out.
        let fields: [String: String]
    }

    func enhance(_ transcript: Transcript) async throws -> Result {
        let utterances = Self.mergeTurns(transcript.utterances, maxMs: maxParagraphMs)
        let remote = Set(transcript.speakers.keys.filter { $0 != TranscriptBuilder.meId })
        Log.info("enhance: \(utterances.count) lines in one call with \(modelName)")

        let me = transcript.speakers[TranscriptBuilder.meId] ?? "Me"
        let system = Self.systemPrompt(me: me, style: style, context: context, fields: fields, notes: fieldNotes)
        let reply = try await withRetry { try await llm.complete(system: system, prompt: Self.render(utterances)) }
        let corrected = Self.parseCorrections(reply)
        let names = Self.parseNames(reply, ids: remote)
        let values = Self.parseFields(reply, names: Set(fields))

        var kept = 0
        var lines: [Utterance] = []
        for (i, u) in utterances.enumerated() {
            if let fixed = corrected[i], Self.accept(original: u.text, corrected: fixed) {
                // An empty edit means the line was only filler sounds.
                if fixed.isEmpty { continue }
                lines.append(Utterance(speaker: u.speaker, start_ms: u.start_ms, end_ms: u.end_ms, text: fixed))
            } else {
                kept += 1
                lines.append(u)
            }
        }

        var speakers = transcript.speakers
        for (id, name) in names where speakers[id] != nil {
            speakers[id] = name
        }

        let result = Transcript(
            created_at: ISO8601DateFormatter().string(from: Date()),
            asr_model: transcript.asr_model,
            speakers: speakers,
            utterances: lines,
            enhanced_by: modelName,
            fields: values.isEmpty ? nil : values
        )
        return Result(transcript: result, keptOriginal: kept, names: names, fields: values)
    }

    private func withRetry<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            Log.warning("enhance: model call failed, retrying once: \(error)")
            return try await body()
        }
    }

    /// Consecutive lines of one speaker joined into paragraphs: the
    /// recognizer splits on pauses, which is noise once nobody else talks.
    static func mergeTurns(_ utterances: [Utterance], maxMs: Int) -> [Utterance] {
        var out: [Utterance] = []
        for u in utterances {
            if let last = out.last, last.speaker == u.speaker, u.end_ms - last.start_ms <= maxMs {
                out[out.count - 1] = Utterance(
                    speaker: last.speaker, start_ms: last.start_ms, end_ms: max(last.end_ms, u.end_ms),
                    text: last.text + " " + u.text)
            } else {
                out.append(u)
            }
        }
        return out
    }

    /// "[id] speaker: text", with speaker ids rather than display names so
    /// the model can name them.
    static func render(_ utterances: [Utterance]) -> String {
        utterances.enumerated().map { i, u in "[\(i)] \(u.speaker): \(u.text)" }.joined(separator: "\n")
    }

    /// Lines of the form "[12] text". Anything else in the reply is ignored.
    static func parseCorrections(_ reply: String) -> [Int: String] {
        var out: [Int: String] = [:]
        for raw in reply.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]"),
                let id = Int(line[line.index(after: line.startIndex)..<close])
            else { continue }
            let text = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if out[id] == nil { out[id] = text }
        }
        return out
    }

    static let speakersMarker = "SPEAKERS:"
    static let fieldsMarker = "FIELDS:"

    /// The JSON object after the last "SPEAKERS:" marker, keeping string
    /// values for known ids.
    static func parseNames(_ reply: String, ids: Set<String>) -> [String: String] {
        jsonStrings(after: speakersMarker, in: reply, keys: ids)
    }

    /// The JSON object after the last "FIELDS:" marker.
    static func parseFields(_ reply: String, names: Set<String>) -> [String: String] {
        names.isEmpty ? [:] : jsonStrings(after: fieldsMarker, in: reply, keys: names)
    }

    /// Non-empty string values for `keys` from the one-line JSON object that
    /// follows the last `marker`.
    static func jsonStrings(after marker: String, in reply: String, keys: Set<String>) -> [String: String] {
        guard let found = reply.range(of: marker, options: .backwards) else { return [:] }
        let line = reply[found.upperBound...].prefix { !$0.isNewline }
        guard let open = line.firstIndex(of: "{"), let close = line.lastIndex(of: "}"), open < close,
            let data = String(line[open...close]).data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var out: [String: String] = [:]
        for (id, value) in json where keys.contains(id) {
            if let name = (value as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                out[id] = name
            }
        }
        return out
    }

    /// Guard against lost or invented content. Short lines may change freely,
    /// and may vanish only if they were short enough to be just filler;
    /// longer ones must keep roughly their length (filler and repeats removed
    /// shrink a line, but never by half).
    static func accept(original: String, corrected: String) -> Bool {
        let o = original.count
        let c = corrected.count
        guard c > 0 else { return o <= 15 }
        guard o >= 40 else { return true }
        let ratio = Double(c) / Double(o)
        return ratio >= 0.5 && ratio <= 1.5
    }

    /// The optional third output line: values for the file name fields.
    static func fieldsStep(_ fields: [String]) -> String {
        guard !fields.isEmpty else { return "" }
        let keys = fields.map { "\"\($0)\"" }.joined(separator: ", ")
        let example = fields.map { "\"\($0)\": \"...\"" }.joined(separator: ", ")
        return """

            3. Then one more line: \(fieldsMarker) followed by a JSON object with the keys \(keys): \
            short plain-text values describing this meeting, used in its file name, for example \
            \(fieldsMarker) {\(example)}
            """
    }

    /// The fixed protocol around the editable style and the context. The
    /// protocol is what the parsing above relies on, so it is not editable.
    static func systemPrompt(
        me: String, style: String, context: String?, fields: [String] = [], notes: [String: String] = [:]
    ) -> String {
        var prompt = """
            You edit an automatic speech recognition transcript of a meeting into clean, readable \
            text and identify who is speaking.

            Input: one paragraph per line, "[id] speaker: text". Speaker "me" is \(me), who recorded \
            the meeting. s1, s2, ... are the other participants; automatic speaker separation may \
            split one person into two ids.

            Output exactly this, and nothing else:
            1. For every input line, in the same order, one line "[id] edited text": the same id, \
            without the speaker. Never merge, split, add or skip lines. If a line is nothing but \
            filler sounds, output its id with nothing after it.
            2. Then one line: \(speakersMarker) followed by a JSON object mapping every \
            participant id (s1, s2, ...) to a name, or null when it is not clear, for example \
            \(speakersMarker) {"s1": "Anna", "s2": null}\(fieldsStep(fields))

            Whatever the instructions below say, never summarize, shorten the content, translate \
            or reorder anything, never drop facts, numbers, names, opinions or questions, and \
            never add anything that was not said.

            ## How to edit
            """
        prompt += "\n\n" + style.trimmingCharacters(in: .whitespacesAndNewlines)
        if let context, !context.isEmpty {
            prompt += "\n\n## Context\n\n" + context.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prompt + FileName.fieldsSection(fields, notes: notes)
    }
}
