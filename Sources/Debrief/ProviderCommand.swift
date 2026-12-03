import ArgumentParser
import Foundation

/// `debrief config provider`: where models come from. CLIs signed in with a
/// subscription are found on their own; APIs are added here with their key.
struct ProviderCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "provider",
        abstract: "List, add or remove model providers (CLIs and APIs).",
        discussion: """
            Built-in: claude-cli (Claude Code), codex-cli (Codex), found on this Mac.
            Known APIs: \(Provider.presets.keys.sorted().joined(separator: ", ")).
            Any other API that speaks the OpenAI chat completions protocol: add it with --base-url.
            Keys are stored in the macOS Keychain, never in the config file.
            """,
        subcommands: [List.self, Add.self, Key.self, Models.self, Remove.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show providers and their models (default).")

        func run() throws {
            for p in Provider.all() {
                let state = p.isReady ? "ready" : p.isCLI ? "not installed" : "no API key"
                let models = p.models.isEmpty ? (p.isCLI ? "its own default" : "none yet") : p.models.joined(separator: ", ")
                print("\(p.id)  \(p.title) · \(state)")
                if let base = p.baseURL { print("  \(base)") }
                print("  models: \(models)")
            }
        }
    }

    struct Add: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add an API provider and ask for its key.",
            discussion: "Examples:\n  debrief config provider add openrouter --model deepseek/deepseek-chat\n"
                + "  debrief config provider add work --base-url https://llm.example.com/v1 --model big")

        @Argument(help: "Provider id: a known API (e.g. openrouter) or a name of your choice.")
        var id: String

        @Option(help: "API base URL, for an API that is not built in.")
        var baseURL: String?

        @Option(help: "Protocol: openai (default) or anthropic.")
        var type: String = "openai"

        @Option(name: .customLong("model"), help: "A model to offer in the menu (repeat for more).")
        var models: [String] = []

        @Flag(help: "The API needs no key (a local server).")
        var noKey = false

        func run() throws {
            guard Provider.builtIn.allSatisfy({ $0.id != id }) else {
                throw ValidationError("\(id) is built in; add models with `debrief config provider models \(id) …`")
            }
            var provider: Provider
            if let preset = Provider.presets[id] {
                provider = Provider(
                    id: id, kind: preset.kind, baseURL: baseURL ?? preset.baseURL,
                    models: models.isEmpty ? preset.models : models, needsKey: preset.needsKey && !noKey)
            } else {
                guard let baseURL else {
                    throw ValidationError("\(id) is not a known API; give its address with --base-url")
                }
                guard let kind = Provider.Kind(rawValue: type), kind == .openai || kind == .anthropic else {
                    throw ValidationError("--type is openai or anthropic")
                }
                provider = Provider(id: id, kind: kind, baseURL: baseURL, models: models, needsKey: !noKey)
            }
            try Config.file.setRaw("providers.\(id)", provider.entry)
            print("added \(id) (\(provider.title))")
            if provider.needsKey { try ProviderCommand.askKey(for: id) }
            if provider.models.isEmpty {
                print("add the models you want in the menu: debrief config provider models \(id) <model> …")
            }
        }
    }

    struct Key: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Set or replace a provider's API key.")

        @Argument(help: "Provider id.")
        var id: String

        func run() throws {
            guard let p = Provider.named(id), !p.isCLI else { throw ValidationError("no API provider \"\(id)\"") }
            try ProviderCommand.askKey(for: id)
        }
    }

    struct Models: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set the models a provider offers in the menu.",
            discussion: "For claude-cli and codex-cli the models are added to the built-in ones.")

        @Argument(help: "Provider id.")
        var id: String

        @Argument(help: "Model names, as the provider writes them.")
        var models: [String]

        func run() throws {
            if Provider.builtIn.contains(where: { $0.id == id }) {
                try Config.file.setRaw("providers.\(id)", models.isEmpty ? nil : ["models": models])
            } else {
                guard var p = Provider.named(id) else { throw ValidationError("no provider \"\(id)\"") }
                p.models = models
                try Config.file.setRaw("providers.\(id)", p.entry)
            }
            print("\(id): \(Provider.named(id)?.models.joined(separator: ", ") ?? "")")
        }
    }

    struct Remove: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove an API provider and its key.")

        @Argument(help: "Provider id.")
        var id: String

        func run() throws {
            try Config.file.setRaw("providers.\(id)", nil)
            Keychain.removeAPIKey(for: id)
            print("removed \(id)")
        }
    }

    /// Reads the key without echoing it and stores it in the Keychain.
    static func askKey(for id: String) throws {
        guard let raw = getpass("API key for \(id): ") else { throw ValidationError("no key entered") }
        let key = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ValidationError("no key entered") }
        try Keychain.setAPIKey(key, for: id)
        print("key saved in the Keychain")
    }
}
