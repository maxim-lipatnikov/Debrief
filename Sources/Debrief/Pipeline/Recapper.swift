import Foundation

/// Layer 3: a short recap of the meeting written by a language model from
/// the (enhanced, if available) transcript. What the recap contains is the
/// editable `recap` prompt; only the framing around it is fixed here.
struct Recapper: Sendable {
    let llm: any LLMBackend
    /// The `recap` prompt: what to write and in which format.
    var instructions: String = Prompts.recapDefault
    /// Free-form Markdown about people, roles and vocabulary.
    let glossary: String?

    func recap(_ transcript: Transcript) async throws -> String {
        let system = Self.systemPrompt(instructions: instructions, glossary: glossary)
        let reply = try await llm.complete(system: system, prompt: Self.render(transcript))
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "[m:ss] Name: text" per paragraph.
    static func render(_ transcript: Transcript) -> String {
        transcript.utterances.map { u in
            let who = transcript.speakers[u.speaker] ?? u.speaker
            return "[\(TranscriptWriter.clock(u.start_ms))] \(who): \(u.text)"
        }.joined(separator: "\n")
    }

    static func systemPrompt(instructions: String, glossary: String?) -> String {
        var prompt = """
            You receive the transcript of a meeting, one paragraph per line: \
            "[m:ss] Speaker: text". Answer with the requested Markdown only, nothing before or \
            after it. Use only what was said in the meeting; never invent facts, names or numbers.

            ## Instructions

            """
        prompt += "\n" + instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let glossary, !glossary.isEmpty {
            prompt += "\n\n## Glossary and context\n\n" + glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prompt
    }
}
