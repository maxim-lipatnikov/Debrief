import Foundation

/// The `file_name` template of the model's files (enhanced, recap), e.g.
/// "{date} {time} {title}". `{date}` and `{time}` come from the recording;
/// every other `{field}` is filled by the first model step that runs
/// (`Enhancer.fields`, else `Recapper.fields`). Empty fields disappear.
struct FileName: Sendable, Equatable {
    let template: String

    static let defaultTemplate = "{date} {time}"
    static let builtIn: Set<String> = ["date", "time"]
    /// Longest value of one model-filled field, in characters.
    static let maxValueLength = 60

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
