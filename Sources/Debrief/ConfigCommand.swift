import ArgumentParser
import Foundation

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Show or change settings.",
        discussion: keyHelp,
        subcommands: [Show.self, Get.self, Set.self, Unset.self, Prompt.self, ProviderCommand.self],
        defaultSubcommand: Show.self
    )

    static let launchKey = "launch_at_login"

    static var keyHelp: String {
        let rows = [(launchKey, "Start Debrief when you log in (true/false).")]
            + Config.settings.map { ($0.key, $0.help) }
        let width = rows.map(\.0.count).max() ?? 0
        return "Settings:\n"
            + rows.map { "  \($0.0.padding(toLength: width, withPad: " ", startingAt: 0))  \($0.1)" }
            .joined(separator: "\n")
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show", abstract: "List all settings (default).")

        func run() throws {
            let file = Config.file
            _ = try file.load()
            print("config: \(file.url.path)\n")
            var rows: [(String, String)] = [(ConfigCommand.launchKey, ConfigCommand.launchState())]
            for s in Config.settings {
                if let value = file.value(s.key) {
                    rows.append((s.key, ConfigCommand.display(value)))
                } else if let d = s.defaultValue {
                    rows.append((s.key, "\(d)  (default)"))
                } else {
                    rows.append((s.key, "not set: \(s.unsetMeaning ?? "")  (default)"))
                }
            }
            let width = rows.map(\.0.count).max() ?? 0
            for (k, v) in rows {
                print("\(k.padding(toLength: width, withPad: " ", startingAt: 0))  \(v)")
            }
        }
    }

    struct Get: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print one setting.")

        @Argument(help: "Setting key, e.g. transcript.dir.")
        var key: String

        func run() throws {
            if key == ConfigCommand.launchKey {
                print(ConfigCommand.launchState())
                return
            }
            guard let s = Config.setting(key) else {
                throw ConfigFile.ConfigError.unknownKey(key)
            }
            if let value = Config.file.value(key) {
                print(ConfigCommand.display(value))
            } else {
                print(s.defaultValue ?? "")
            }
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Change a setting.")

        @Argument(help: "Setting key, e.g. transcript.dir.")
        var key: String

        @Argument(help: "New value.")
        var value: String

        func run() throws {
            if key == ConfigCommand.launchKey {
                try ConfigCommand.setLaunchAtLogin(value)
                return
            }
            try Config.file.set(key, to: value)
            print("\(key) = \(ConfigCommand.display(Config.file.value(key) ?? value))")
            if key == "recordings_dir" {
                print("restart Debrief (Quit, then open it again) to use the new folder")
            }
        }
    }

    struct Unset: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Reset a setting to its default.")

        @Argument(help: "Setting key, e.g. transcript.dir.")
        var key: String

        func run() throws {
            try Config.file.unset(key)
            let s = Config.setting(key)
            print("\(key) reset to default: \(s?.defaultValue ?? s?.unsetMeaning ?? "")")
        }
    }

    struct Prompt: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Edit the instructions for an LLM step.",
            discussion: """
                Opens your copy in $EDITOR (or the default text editor), creating it from the \
                default first. Without a copy, the built-in default is used.
                Prompts: \(Prompts.names.joined(separator: ", ")).
                """)

        @Argument(help: "Prompt name, e.g. enhance.")
        var name: String

        @Flag(help: "Replace your copy with the current default.")
        var reset = false

        @Flag(help: "Print the prompt in use instead of opening it.")
        var print = false

        func run() throws {
            guard let fallback = Prompts.defaultText(name) else {
                throw ValidationError("unknown prompt \"\(name)\"; prompts: \(Prompts.names.joined(separator: ", "))")
            }
            let url = Prompts.url(name)
            if print {
                Swift.print(Prompts.load(name))
                return
            }
            let exists = FileManager.default.fileExists(atPath: url.path)
            if reset || !exists {
                try FileManager.default.createDirectory(at: Prompts.dir, withIntermediateDirectories: true)
                try Data((fallback + "\n").utf8).write(to: url, options: .atomic)
                Swift.print(reset ? "reset to default: \(url.path)" : "created from default: \(url.path)")
                if reset { return }
            }
            try ConfigCommand.openInEditor(url)
        }
    }

    /// $EDITOR in this terminal when set, otherwise the default text editor.
    static func openInEditor(_ url: URL) throws {
        let env = ProcessInfo.processInfo.environment
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        if let editor = env["VISUAL"] ?? env["EDITOR"], !editor.isEmpty {
            process.arguments = ["-c", "\(editor) \"$1\"", "sh", url.path]
        } else {
            process.arguments = ["-c", "open -t \"$1\"", "sh", url.path]
        }
        try process.run()
        process.waitUntilExit()
    }

    static func display(_ value: Any) -> String {
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
            return n.boolValue ? "true" : "false"
        }
        if let d = value as? Double { return d == d.rounded() ? String(Int(d)) : String(d) }
        return "\(value)"
    }

    static func launchState() -> String {
        MainActor.assumeIsolated {
            switch LaunchAtLogin.state {
            case .enabled: return "true"
            case .disabled: return "false"
            case .unavailable: return "unavailable (only when Debrief.app is installed)"
            }
        }
    }

    static func setLaunchAtLogin(_ raw: String) throws {
        let want: Bool
        switch raw.lowercased() {
        case "true", "yes", "on", "1": want = true
        case "false", "no", "off", "0": want = false
        default:
            throw ConfigFile.ConfigError.invalidValue(key: launchKey, expected: .bool, got: raw)
        }
        try MainActor.assumeIsolated {
            switch LaunchAtLogin.state {
            case .unavailable:
                throw ValidationError("launch at login works only when Debrief.app is installed")
            case .enabled where !want, .disabled where want:
                try LaunchAtLogin.toggle()
            default:
                break
            }
        }
        print("\(launchKey) = \(launchState())")
    }
}
