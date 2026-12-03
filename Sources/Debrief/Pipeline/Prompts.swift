import Foundation

/// Editable instructions for the LLM steps. Defaults ship in code; the
/// user's copy in ~/.config/debrief/prompts/<name>.md replaces the default
/// once it exists and is not empty. `debrief config prompt <name>` creates
/// that copy and opens it.
enum Prompts {
    static let names = ["enhance", "recap"]

    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/debrief/prompts", isDirectory: true)
    }

    static func url(_ name: String) -> URL {
        dir.appendingPathComponent("\(name).md")
    }

    static func defaultText(_ name: String) -> String? {
        switch name {
        case "enhance": return enhanceDefault
        case "recap": return recapDefault
        default: return nil
        }
    }

    /// The user's copy, created from the default when missing.
    static func userCopy(_ name: String) throws -> URL {
        let url = url(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(((defaultText(name) ?? "") + "\n").utf8).write(to: url, options: .atomic)
        return url
    }

    /// The user's copy if there is one with content, otherwise the default.
    static func load(_ name: String) -> String {
        if let text = try? String(contentsOf: url(name), encoding: .utf8),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return text
        }
        return defaultText(name) ?? ""
    }

    /// Style of the enhanced transcript: what to fix, how to write terms,
    /// numbers and speaker names. The input/output protocol is not here: it
    /// is fixed in `Enhancer.systemPrompt`.
    static let enhanceDefault = """
        Produce a clean verbatim transcript:
        - Keep the meeting's language, including switches between languages mid-sentence.
        - Fix misheard and non-existent words using the conversation, the topic and the glossary.
        - Spell names of products, companies and technical terms as they are usually written \
        ("get hub" -> "GitHub"). Keep slang as it is spoken.
        - Write numbers as digits ("thirty percent" -> "30%").
        - Remove filler sounds (uh, um), stutters, repetitions and false starts. Keep filler \
        words (like, you know).
        - Fix grammar and punctuation, keeping the speaker's own words and style.

        Name a speaker only when the conversation or the glossary makes it clear. Write names \
        as the glossary writes them, otherwise as they are spoken.

        File name fields, when asked for: title is 2-5 words on what the meeting was about; if \
        the glossary names this meeting, use that name.
        """

    /// What the recap contains and how it looks. The model sees the
    /// transcript as "[m:ss] Speaker: text" lines.
    static let recapDefault = """
        Write a short recap of the meeting for someone who missed it.

        **Participants:** names
        **Topics:** comma-separated

        ### Discussed
        **Topic** [m:ss]: 2-4 sentences with the substance and key facts, not a retelling of \
        the dialogue.

        ### Decisions
        - ...

        ### Action items
        - Owner: task (deadline if mentioned)

        ### Open questions
        - ...

        Write in the language of the meeting. Skip empty sections. Up to 500 words: a short \
        meeting gets a short recap. No intro or comments.
        """
}
