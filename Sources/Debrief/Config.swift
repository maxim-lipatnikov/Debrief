import Foundation

/// User settings in ~/.config/debrief/config.json, edited with
/// `debrief config` (and later the settings window). Keys are dotted paths
/// into the JSON object, e.g. `transcript.dir` is `{"transcript": {"dir": …}}`.
/// Anything not set falls back to the default in `Config.settings`.
enum Config {
    static var path: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/debrief/config.json")
    }

    enum Kind: String, Sendable {
        case text, path, bool, number
    }

    struct Setting: Sendable {
        let key: String
        let kind: Kind
        /// Shown when unset; nil means "no default" with `unsetMeaning` explaining it.
        let defaultValue: String?
        let unsetMeaning: String?
        let help: String
    }

    /// Every setting stored in the config file. `launch_at_login` is not
    /// stored: it is the login-item state of the app itself.
    static let settings: [Setting] = [
        Setting(
            key: "name", kind: .text, defaultValue: "Me", unsetMeaning: nil,
            help: "How your own lines (the microphone track) are labeled."),
        Setting(
            key: "recordings_dir", kind: .path, defaultValue: "~/Recordings", unsetMeaning: nil,
            help: "Where recordings are saved. Restart Debrief after changing it."),
        Setting(
            key: "mic_voice_processing", kind: .bool, defaultValue: "false", unsetMeaning: nil,
            help: "Apple echo cancellation on the microphone. Turn on for calls on laptop speakers."),
        Setting(
            key: "updates.check", kind: .bool, defaultValue: "true", unsetMeaning: nil,
            help: "Look for new versions on GitHub; the menu then offers Update to …"),
        Setting(
            key: "transcript.enabled", kind: .bool, defaultValue: "true", unsetMeaning: nil,
            help: "Transcribe automatically when a recording stops."),
        Setting(
            key: "transcript.dir", kind: .path, defaultValue: "~/Documents/Debrief/Transcripts",
            unsetMeaning: nil,
            help: "Folder for transcripts, named by file_name."),
        Setting(
            key: "transcript.diarization_threshold", kind: .number, defaultValue: "0.6",
            unsetMeaning: nil,
            help: "Speaker separation: raise if one person is split in two, lower if people merge."),
        Setting(
            key: "enhance.enabled", kind: .bool, defaultValue: "false", unsetMeaning: nil,
            help: "After each transcript, let a language model fix terms, names and punctuation."),
        Setting(
            key: "enhance.model", kind: .text, defaultValue: "claude-cli:sonnet", unsetMeaning: nil,
            help: "Model for enhancing, as provider:model, e.g. claude-cli:opus, codex-cli, openrouter:deepseek/deepseek-chat. See `debrief config provider`."),
        Setting(
            key: "enhance.effort", kind: .text, defaultValue: nil,
            unsetMeaning: "the model's default",
            help: "Reasoning effort in the provider's levels (Claude: low…max, Codex: minimal…xhigh, OpenAI/OpenRouter: low…high). More is slower and uses more of your limits."),
        Setting(
            key: "enhance.dir", kind: .path, defaultValue: "~/Documents/Debrief/Enhanced",
            unsetMeaning: nil,
            help: "Folder for enhanced transcripts, named like the transcript plus \" (enhanced)\"."),
        Setting(
            key: "recap.enabled", kind: .bool, defaultValue: "false", unsetMeaning: nil,
            help: "After the transcript, let a language model write a short recap of the meeting."),
        Setting(
            key: "recap.model", kind: .text, defaultValue: "claude-cli:sonnet", unsetMeaning: nil,
            help: "Model for the recap, as provider:model."),
        Setting(
            key: "recap.effort", kind: .text, defaultValue: nil,
            unsetMeaning: "the model's default",
            help: "Reasoning effort for the recap, in the provider's levels."),
        Setting(
            key: "recap.dir", kind: .path, defaultValue: "~/Documents/Debrief/Recaps",
            unsetMeaning: nil,
            help: "Folder for recaps, named like the transcript plus \" (recap)\"."),
        Setting(
            key: "file_name", kind: .text, defaultValue: FileName.defaultTemplate, unsetMeaning: nil,
            help: "Name of transcripts, enhanced transcripts and recaps: {date} and {time} of the recording, plus any {field} the model fills, e.g. \"{date} {time} {title}\". A transcript is \"{date} {time}\" until a model step names the meeting."),
        Setting(
            key: "context", kind: .path, defaultValue: defaultContext, unsetMeaning: nil,
            help: "Markdown file with people, roles and terms the model should know. Used if it exists."),
    ]

    static let defaultContext = "~/.config/debrief/context.md"

    static func setting(_ key: String) -> Setting? {
        settings.first { $0.key == key }
    }

    static var file: ConfigFile { ConfigFile(url: path) }

    // MARK: - Typed accessors

    static func name() -> String {
        file.string("name") ?? "Me"
    }

    /// The configured recordings root, or nil if unset.
    static func recordingsDir() -> URL? {
        file.string("recordings_dir").map(expand)
    }

    static func micVoiceProcessing() -> Bool {
        file.bool("mic_voice_processing") ?? false
    }

    /// Settings for the local transcript (layer 1).
    struct Transcription: Sendable {
        var enabled = true
        /// Where transcript Markdown goes; nil means the session folder
        /// (only for runs against another recordings root, e.g. test fixtures).
        var outputDir: URL?
        var meLabel = "Me"
        var diarizationThreshold = 0.6
    }

    static func transcription() -> Transcription {
        let f = file
        var t = Transcription()
        if let v = f.bool("transcript.enabled") { t.enabled = v }
        t.outputDir = expand(f.string("transcript.dir") ?? setting("transcript.dir")!.defaultValue!)
        t.meLabel = f.string("name") ?? t.meLabel
        if let v = f.number("transcript.diarization_threshold") { t.diarizationThreshold = v }
        return t
    }

    /// Settings of a step done by a language model (enhance, recap).
    struct LLMStep: Sendable {
        var enabled = false
        var model = "claude-cli:sonnet"
        var effort: String?
        /// Where the step's Markdown goes; nil means next to the transcript.
        var outputDir: URL?

        /// "claude-cli:opus (medium)", for logs and front matter.
        var label: String { effort.map { "\(model) (\($0))" } ?? model }
    }

    /// The LLM-enhanced transcript (layer 2).
    static func enhancement() -> LLMStep { llmStep("enhance") }

    /// The recap of the meeting (layer 3).
    static func recap() -> LLMStep { llmStep("recap") }

    private static func llmStep(_ key: String) -> LLMStep {
        let f = file
        var step = LLMStep()
        if let v = f.bool("\(key).enabled") { step.enabled = v }
        if let v = f.string("\(key).model") { step.model = v }
        step.effort = f.string("\(key).effort")
        step.outputDir = expand(f.string("\(key).dir") ?? setting("\(key).dir")!.defaultValue!)
        return step
    }

    static func fileName() -> FileName {
        FileName(file.string("file_name") ?? FileName.defaultTemplate)
    }

    /// What each file name field means (`file_fields`, edited in the File
    /// Name window).
    static func fieldNotes() -> [String: String] {
        guard let stored = file.value("file_fields") as? [String: Any] else { return FileName.defaultNotes }
        return stored.compactMapValues { $0 as? String }
    }

    /// The context shared by the LLM steps.
    enum ContextSource: Sendable {
        case none
        case file(URL)
        /// The user configured a path that does not exist.
        case missing(URL)
    }

    static func contextFile() -> ContextSource {
        migrateGlossary()
        let configured = file.string("context")
        let url = expandFile(configured ?? defaultContext)
        if FileManager.default.fileExists(atPath: url.path) { return .file(url) }
        return configured != nil ? .missing(url) : .none
    }

    /// Early versions called the context the glossary (`glossary.md`, the
    /// `glossary` key): carry both over, never replacing an existing context.
    static func migrateGlossary(file: ConfigFile = Config.file, folder: URL = expandFile(defaultContext).deletingLastPathComponent()) {
        if let old = file.string("glossary") {
            if file.string("context") == nil { try? file.setRaw("context", old) }
            try? file.setRaw("glossary", nil)
        }
        let old = folder.appendingPathComponent("glossary.md"), new = folder.appendingPathComponent("context.md")
        let fm = FileManager.default
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new) }
    }

    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Recordings", isDirectory: true)

    /// Resolve the recordings root from an optional CLI override.
    static func resolveRoot(cliOverride: String?) -> URL {
        if let cliOverride { return expand(cliOverride) }
        return recordingsDir() ?? defaultRoot
    }

    static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func expandFile(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: false)
    }
}

/// Reads and writes the JSON config file by dotted key. Unknown keys are
/// preserved on write. A malformed file is reported, not silently replaced.
struct ConfigFile: Sendable {
    let url: URL

    enum ConfigError: Error, CustomStringConvertible {
        case unknownKey(String)
        case invalidValue(key: String, expected: Config.Kind, got: String)
        case malformed(URL)

        var description: String {
            switch self {
            case .unknownKey(let k): return "unknown setting \"\(k)\" (see `debrief config`)"
            case .invalidValue(let k, let kind, let v):
                let hint = kind == .bool ? "true or false" : kind == .number ? "a number" : kind.rawValue
                return "\(k) expects \(hint), got \"\(v)\""
            case .malformed(let url): return "\(url.path) is not valid JSON; fix or delete it"
            }
        }
    }

    func load() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard
            let data = try? Data(contentsOf: url),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ConfigError.malformed(url) }
        return json
    }

    /// The raw stored value, or nil when unset or the file is unreadable.
    func value(_ key: String) -> Any? {
        let root: [String: Any]
        do { root = try load() } catch {
            Log.warning("\(error)")
            return nil
        }
        var node: Any? = root
        for part in key.split(separator: ".") {
            node = (node as? [String: Any])?[String(part)]
        }
        return node
    }

    func string(_ key: String) -> String? {
        (value(key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func bool(_ key: String) -> Bool? {
        guard let n = value(key) as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    func number(_ key: String) -> Double? {
        guard let n = value(key) as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    /// Parse `raw` according to the setting's kind and store it.
    func set(_ key: String, to raw: String) throws {
        guard let setting = Config.setting(key) else { throw ConfigError.unknownKey(key) }
        let value: Any
        switch setting.kind {
        case .text, .path:
            value = raw
        case .bool:
            switch raw.lowercased() {
            case "true", "yes", "on", "1": value = true
            case "false", "no", "off", "0": value = false
            default: throw ConfigError.invalidValue(key: key, expected: .bool, got: raw)
            }
        case .number:
            guard let d = Double(raw.replacingOccurrences(of: ",", with: ".")) else {
                throw ConfigError.invalidValue(key: key, expected: .number, got: raw)
            }
            value = d
        }
        var root = try load()
        Self.assign(&root, path: key.split(separator: ".").map(String.init), value: value)
        try write(root)
    }

    func unset(_ key: String) throws {
        guard Config.setting(key) != nil else { throw ConfigError.unknownKey(key) }
        var root = try load()
        Self.assign(&root, path: key.split(separator: ".").map(String.init), value: nil)
        try write(root)
    }

    /// Store any JSON value (or remove it with nil) at a dotted key that is
    /// not in the settings table, such as `providers.openrouter`.
    func setRaw(_ key: String, _ value: Any?) throws {
        var root = try load()
        Self.assign(&root, path: key.split(separator: ".").map(String.init), value: value)
        try write(root)
    }

    private static func assign(_ dict: inout [String: Any], path: [String], value: Any?) {
        guard let head = path.first else { return }
        if path.count == 1 {
            dict[head] = value
            return
        }
        var child = dict[head] as? [String: Any] ?? [:]
        assign(&child, path: Array(path.dropFirst()), value: value)
        dict[head] = child.isEmpty ? nil : child
    }

    private func write(_ root: [String: Any]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try (data + Data("\n".utf8)).write(to: url, options: .atomic)
    }
}
