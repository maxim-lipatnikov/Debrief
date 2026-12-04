import Foundation

/// The `file_name` template of a session's files (transcript, enhanced,
/// recap), e.g. "{date} {time} {title}". `{date}` and `{time}` come from the
/// recording; every other `{field}` is filled by the first model step that
/// runs (`Enhancer.fields`, else `Recapper.fields`) from the field's
/// description (`file_fields`). Fields without a description, and empty
/// values, disappear.
struct FileName: Sendable, Equatable {
    let template: String

    static let defaultTemplate = "{date} {time}"
    static let builtIn: Set<String> = ["date", "time"]
    /// Longest value of one model-filled field, in characters.
    static let maxValueLength = 60
    /// What each model-filled field means, sent to the model with the field.
    /// `participants` has none: an example of a field that stays empty.
    static let defaultNotes = [
        "title": "2-5 words on what the meeting was about; if the context names this meeting, use that name",
        "participants": "",
    ]

    init(_ template: String) {
        let trimmed = template.trimmingCharacters(in: .whitespaces)
        self.template = trimmed.isEmpty ? Self.defaultTemplate : trimmed
    }

    /// Fields the model must fill, in order of appearance, without repeats.
    var fields: [String] {
        var out: [String] = []
        for name in Self.placeholders(in: template) where !Self.builtIn.contains(name) && !out.contains(name) {
            out.append(name)
        }
        return out
    }

    /// The file name without extension. Falls back to the default template
    /// when everything renders empty.
    func render(start: Date, values: [String: String]) -> String {
        var result = template
        for name in Self.placeholders(in: template) {
            let value: String
            switch name {
            case "date": value = Self.stamp(start, "yyyy-MM-dd")
            case "time": value = Self.stamp(start, "HH-mm")
            default: value = Self.clean(String(Self.clean(values[name] ?? "").prefix(Self.maxValueLength)))
            }
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        result = Self.clean(result)
        if result.isEmpty, template != Self.defaultTemplate {
            return FileName(Self.defaultTemplate).render(start: start, values: [:])
        }
        return result
    }

    /// The template's fields that have a description: only these are asked
    /// of the model.
    func fields(described notes: [String: String]) -> [String] {
        fields.filter { !(notes[$0] ?? "").isEmpty }
    }

    /// "name: what it means" lines, as the File Name window shows them: the
    /// template's fields first, then the other notes. A field without a
    /// description stays empty.
    static func parseNotes(_ text: String) -> [String: String] {
        var notes: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            let name = parts[0].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "{}")).lowercased()
            guard name.range(of: #"^[a-z][a-z0-9_]*$"#, options: .regularExpression) != nil,
                !builtIn.contains(name)
            else { continue }
            notes[name] = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        }
        return notes
    }

    func notesText(_ notes: [String: String]) -> String {
        let names = fields + notes.keys.filter { !fields.contains($0) }.sorted()
        return names.map { "\($0): \(notes[$0] ?? "")" }.joined(separator: "\n")
    }

    /// The prompt section saying what each requested field means.
    static func fieldsSection(_ fields: [String], notes: [String: String]) -> String {
        guard !fields.isEmpty else { return "" }
        let lines = fields.map { name in "- \(name): \(notes[name] ?? "")" }
        return "\n\n## File name fields\n\n" + lines.joined(separator: "\n")
    }

    /// Names inside braces: lowercase letters, digits and underscores.
    static func placeholders(in template: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"\{([a-z][a-z0-9_]*)\}"#)
        let range = NSRange(template.startIndex..., in: template)
        return pattern.matches(in: template, range: range).compactMap {
            Range($0.range(at: 1), in: template).map { String(template[$0]) }
        }
    }

    /// Safe for file names on macOS and in Obsidian links: no path or link
    /// characters, one space between words, no dangling separators.
    static func clean(_ value: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|[]#^").union(.newlines).union(.controlCharacters)
        var s = value.components(separatedBy: banned).joined(separator: " ")
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -_.,;"))
        return s
    }

    private static func stamp(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: date)
    }
}
