import ArgumentParser
import Foundation

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Show or change settings.",
        discussion: keyHelp,
        subcommands: [Show.self, Get.self, Set.self, Unset.self],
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
