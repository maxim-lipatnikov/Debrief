import Foundation

/// Layer 2: an LLM edit of the local transcript into readable text. Lines in
/// a row from one speaker become one paragraph; the model then fixes
/// misrecognized words and broken sentences, drops filler sounds, and names
/// the remote speakers when the conversation makes it clear who they are.
///
/// The raw transcript is never changed. Every edited paragraph is checked
/// against its original: a missing one, or one whose length changed too much
/// (a sign of summarizing or inventing), keeps the original text.
struct Enhancer: Sendable {
    let llm: any LLMBackend
    let modelName: String
    /// Free-form Markdown about people, roles and vocabulary.
    let glossary: String?
    var maxChunkChars = 12_000
    var parallelCalls = 3
    /// Paragraphs from one speaker stop growing past this length, so
    /// timestamps stay useful for finding a moment in a long monologue.
    var maxParagraphMs = 180_000
    /// Lines from the previous part shown to the model for continuity.
    var contextLines = 3

    struct Result: Sendable {
        let transcript: Transcript
        /// Lines where the correction was rejected and the original kept.
        let keptOriginal: Int
        /// Speaker id → name found by the model.
        let names: [String: String]
    }

    func enhance(_ transcript: Transcript) async throws -> Result {
        let utterances = Self.mergeTurns(transcript.utterances, maxMs: maxParagraphMs)
        let chunks = Self.chunks(utterances, speakers: transcript.speakers, maxChars: maxChunkChars)
        Log.info("enhance: \(utterances.count) lines in \(chunks.count) part(s) with \(modelName)")

        async let namesTask = speakerNames(transcript)
        let corrected = try await correctAll(chunks, utterances: utterances, speakers: transcript.speakers)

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

        // A failed naming call is not worth losing the corrections over.
        let names: [String: String]
        do { names = try await namesTask } catch {
            Log.warning("enhance: speaker naming failed: \(error)")
            names = [:]
        }
        var speakers = transcript.speakers
        for (id, name) in names where id != TranscriptBuilder.meId && speakers[id] != nil {
            speakers[id] = name
        }

        let result = Transcript(
            created_at: ISO8601DateFormatter().string(from: Date()),
            asr_model: transcript.asr_model,
            speakers: speakers,
            utterances: lines,
            enhanced_by: modelName
        )
        return Result(transcript: result, keptOriginal: kept, names: names)
    }

    // MARK: - Correction

    private func correctAll(
        _ chunks: [[Int]], utterances: [Utterance], speakers: [String: String]
    ) async throws -> [Int: String] {
        let system = Self.correctionSystemPrompt(glossary: glossary)
        var merged: [Int: String] = [:]
        try await withThrowingTaskGroup(of: [Int: String].self) { group in
            var next = 0
            func addNext() {
                guard next < chunks.count else { return }
                let ids = chunks[next]
                let part = next + 1
                next += 1
                let before = Array(max(0, ids[0] - contextLines)..<ids[0])
                let prompt = Self.prompt(lines: ids, context: before, utterances: utterances, speakers: speakers)
                group.addTask {
                    let reply = try await withRetry { try await llm.complete(system: system, prompt: prompt) }
                    let parsed = Self.parseCorrections(reply)
                    Log.info("enhance: part \(part)/\(chunks.count) done")
                    return parsed.filter { ids.contains($0.key) }
                }
            }
            for _ in 0..<min(parallelCalls, chunks.count) { addNext() }
            while let result = try await group.next() {
                merged.merge(result) { a, _ in a }
                addNext()
            }
        }
        return merged
    }

    private func withRetry<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            Log.warning("enhance: model call failed, retrying once: \(error)")
            return try await body()
        }
    }

    /// Split line indices into consecutive groups of at most `maxChars` text.
    static func chunks(_ utterances: [Utterance], speakers: [String: String], maxChars: Int) -> [[Int]] {
        var out: [[Int]] = []
        var current: [Int] = []
        var size = 0
        for (i, u) in utterances.enumerated() {
            let length = u.text.count + 24
            if !current.isEmpty, size + length > maxChars {
                out.append(current)
                current = []
                size = 0
            }
            current.append(i)
            size += length
        }
        if !current.isEmpty { out.append(current) }
        return out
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

    static func prompt(lines ids: [Int], context: [Int], utterances: [Utterance], speakers: [String: String])
        -> String
    {
        var parts: [String] = []
        if !context.isEmpty {
            parts.append("Previous lines, for context only (do not output them):")
            parts.append(renderLines(context, utterances: utterances, speakers: speakers))
            parts.append("")
            parts.append("Lines to edit:")
        }
        parts.append(renderLines(ids, utterances: utterances, speakers: speakers))
        return parts.joined(separator: "\n")
    }

    static func renderLines(_ ids: [Int], utterances: [Utterance], speakers: [String: String]) -> String {
        ids.map { i in
            let u = utterances[i]
            return "[\(i)] \(speakers[u.speaker] ?? u.speaker): \(u.text)"
        }.joined(separator: "\n")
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

    static func correctionSystemPrompt(glossary: String?) -> String {
        var prompt = """
            You edit an automatic speech recognition transcript of a work meeting into clean, \
            readable text. Speakers may switch languages or use foreign terms mid-sentence. The \
            recognizer makes many mistakes: misheard words, words that do not exist, words \
            spelled in the wrong script, broken sentence boundaries.

            Each input line is "[id] Speaker: text". For every line to edit, output exactly one line \
            "[id] edited text": the same id, in the same order, without the speaker label.

            Edit like a careful human transcriber producing a clean verbatim transcript:
            - Restore what the speaker actually meant to say: replace misheard and non-existent words \
            with the right ones, using the conversation, the topic and the glossary.
            - Write names and technical terms the way they are normally written \
            ("get hub" -> "GitHub").
            - Remove filler sounds and hesitations (uh, um, hmm), stutters, \
            accidental repetitions and false starts.
            - Fix grammar, word endings, punctuation and sentence boundaries so every sentence reads \
            naturally, while keeping the speaker's own words and conversational style.

            Never:
            - summarize, shorten the content, translate or reorder anything;
            - drop facts, numbers, names, opinions or questions;
            - merge, split, add or skip lines;
            - add anything that was not said. If a fragment is truly unintelligible, keep its best \
            reading.

            If a line is nothing but filler sounds, output its id with nothing after it.
            Output only the edited lines, nothing else.
            """
        if let glossary, !glossary.isEmpty {
            prompt += "\n\nGlossary and context:\n\n" + glossary
        }
        return prompt
    }

    // MARK: - Speaker names

    /// Ask the model who the remote speakers are. Long meetings are cut: the
    /// introductions that give names away usually come early.
    private func speakerNames(_ transcript: Transcript) async throws -> [String: String] {
        let remote = transcript.speakers.keys.filter { $0 != TranscriptBuilder.meId }
        guard !remote.isEmpty else { return [:] }
        var lines: [String] = []
        var size = 0
        for u in transcript.utterances {
            let who = u.speaker == TranscriptBuilder.meId
                ? "me (\(transcript.speakers[u.speaker] ?? "me"))" : u.speaker
            let line = "[\(who)] \(u.text)"
            size += line.count
            if size > 60_000 { break }
            lines.append(line)
        }
        let reply = try await llm.complete(
            system: Self.namingSystemPrompt(glossary: glossary), prompt: lines.joined(separator: "\n"))
        return Self.parseNames(reply, ids: Set(remote))
    }

    /// The first JSON object in the reply, keeping string values for known ids.
    static func parseNames(_ reply: String, ids: Set<String>) -> [String: String] {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
            let data = String(reply[open...close]).data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var out: [String: String] = [:]
        for (id, value) in json where ids.contains(id) {
            if let name = (value as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                out[id] = name
            }
        }
        return out
    }

    static func namingSystemPrompt(glossary: String?) -> String {
        var prompt = """
            You identify the speakers of a meeting transcript. Each line starts with the speaker id \
            in brackets; "me" is the person who recorded the meeting, the others are remote \
            participants (s1, s2, ...). Automatic speaker separation may split one person into \
            two ids.

            Decide each remote id's real name from the conversation: people greeting or addressing \
            each other, introductions, roles, and the context below. Name an id only when the \
            evidence is clear; otherwise use null. Write names as the context writes them, \
            otherwise as they are spoken.

            Answer with one JSON object mapping every remote id to a name or null, for example \
            {"s1": "Anna", "s2": null}, and nothing else.
            """
        if let glossary, !glossary.isEmpty {
            prompt += "\n\nContext:\n\n" + glossary
        }
        return prompt
    }
}
