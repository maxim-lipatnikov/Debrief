import Foundation

/// Layer 3: a short recap of the meeting written by a language model from
/// the (enhanced, if available) transcript. What the recap contains is the
/// editable `recap` prompt; only the framing around it is fixed here.
struct Recapper: Sendable {
    let llm: any LLMBackend
    /// The `recap` prompt: what to write and in which format.
    var instructions: String = Prompts.recapDefault
    /// Free-form Markdown about people, roles and vocabulary.
    let context: String?
    /// `file_name` fields to fill, when enhance has not (see `FileName`).
    var fields: [String] = []
    /// What each field means (`FileName.defaultNotes`).
    var fieldNotes: [String: String] = [:]

    /// The recap Markdown, and values for `fields`.
    func recap(_ transcript: Transcript) async throws -> (String, [String: String]) {
        let system = Self.systemPrompt(instructions: instructions, context: context, fields: fields, notes: fieldNotes)
        let reply = try await llm.complete(system: system, prompt: Self.render(transcript))
        return Self.split(reply, fields: fields)
    }

    /// The recap without its trailing FIELDS line, and that line's values.
    static func split(_ reply: String, fields: [String]) -> (String, [String: String]) {
        guard !fields.isEmpty, let marker = reply.range(of: Enhancer.fieldsMarker, options: .backwards) else {
            return (reply.trimmingCharacters(in: .whitespacesAndNewlines), [:])
        }
        let lineStart = reply[..<marker.lowerBound].lastIndex(of: "\n").map { reply.index(after: $0) }
            ?? reply.startIndex
        let values = Enhancer.parseFields(reply, names: Set(fields))
        let body = reply[..<lineStart].trimmingCharacters(in: .whitespacesAndNewlines)
        return (body, values)
    }

    /// "[m:ss] Name: text" per paragraph.
    static func render(_ transcript: Transcript) -> String {
        transcript.utterances.map { u in
            let who = transcript.speakers[u.speaker] ?? u.speaker
            return "[\(TranscriptWriter.clock(u.start_ms))] \(who): \(u.text)"
        }.joined(separator: "\n")
    }

    static func systemPrompt(
        instructions: String, context: String?, fields: [String] = [], notes: [String: String] = [:]
    ) -> String {
        var prompt = """
            You receive the transcript of a meeting, one paragraph per line: \
            "[m:ss] Speaker: text". Answer with the requested Markdown only, nothing before or \
            after it. Use only what was said in the meeting; never invent facts, names or numbers.\(fieldsStep(fields))

            ## Instructions

            """
        prompt += "\n" + instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let context, !context.isEmpty {
            prompt += "\n\n## Context\n\n" + context.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prompt + FileName.fieldsSection(fields, notes: notes)
    }

    static func fieldsStep(_ fields: [String]) -> String {
        guard !fields.isEmpty else { return "" }
        let keys = fields.map { "\"\($0)\"" }.joined(separator: ", ")
        let example = fields.map { "\"\($0)\": \"...\"" }.joined(separator: ", ")
        return """

            After the recap, end with one line: \(Enhancer.fieldsMarker) followed by a JSON object \
            with the keys \(keys): short plain-text values describing this meeting, used in its \
            file name, for example \(Enhancer.fieldsMarker) {\(example)}
            """
    }
}
