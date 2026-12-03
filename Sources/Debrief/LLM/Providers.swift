import Foundation
import Security

/// Where models come from. Two kinds:
/// - command-line tools signed in with the user's subscription (`claude-cli`,
///   `codex-cli`), found on the Mac, nothing to configure;
/// - HTTP APIs with a key: the Anthropic API, or any API that speaks the
///   OpenAI chat completions protocol (OpenAI, OpenRouter, DeepSeek, Ollama…).
///   They live under `providers` in the config file; keys live in the Keychain.
///
/// A step's model is written `provider:model`, e.g. `openrouter:deepseek/deepseek-chat`.
struct Provider: Equatable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case claudeCLI = "claude-cli"
        case codexCLI = "codex-cli"
        case anthropic
        case openai
    }

    let id: String
    let kind: Kind
    /// API base URL, e.g. https://openrouter.ai/api/v1 (APIs only).
    var baseURL: String?
    /// Models offered in the menu, in order. Any other model still works
    /// when written into the config by hand.
    var models: [String]
    /// Whether the API needs a key (local servers such as Ollama do not).
    var needsKey: Bool

    var isCLI: Bool { kind == .claudeCLI || kind == .codexCLI }

    /// Reasoning effort levels the provider accepts, in its own words;
    /// empty when it has none (most OpenAI-compatible APIs).
    var efforts: [String] {
        switch kind {
        case .claudeCLI, .anthropic: return ["low", "medium", "high", "xhigh", "max"]
        case .codexCLI: return ["minimal", "low", "medium", "high", "xhigh"]
        case .openai: return Self.presets[id]?.efforts ?? []
        }
    }

    /// Shown in the menu and in `debrief config provider`.
    var title: String {
        switch id {
        case "claude-cli": return "Claude Code"
        case "codex-cli": return "Codex"
        default: return Self.presets[id]?.title ?? id
        }
    }

    // MARK: - Built-in CLIs and API presets

    static let builtIn: [Provider] = [
        Provider(id: "claude-cli", kind: .claudeCLI, models: ["opus", "sonnet", "haiku"], needsKey: false),
        // Empty: Codex picks its default model.
        Provider(id: "codex-cli", kind: .codexCLI, models: [], needsKey: false),
    ]

    struct Preset: Sendable {
        let title: String
        let kind: Kind
        let baseURL: String
        let models: [String]
        let needsKey: Bool
        var efforts: [String] = []
    }

    /// Known APIs, so `debrief config provider add openrouter` needs only a key.
    /// Anything else that speaks the OpenAI protocol is added with `--base-url`.
    static let presets: [String: Preset] = [
        "anthropic": Preset(
            title: "Anthropic API", kind: .anthropic, baseURL: "https://api.anthropic.com/v1",
            models: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"], needsKey: true),
        "openai": Preset(
            title: "OpenAI API", kind: .openai, baseURL: "https://api.openai.com/v1", models: [], needsKey: true,
            efforts: ["minimal", "low", "medium", "high"]),
        // OpenRouter maps these to each model's own setting, or ignores them.
        "openrouter": Preset(
            title: "OpenRouter", kind: .openai, baseURL: "https://openrouter.ai/api/v1", models: [], needsKey: true,
            efforts: ["low", "medium", "high"]),
        "deepseek": Preset(
            title: "DeepSeek", kind: .openai, baseURL: "https://api.deepseek.com/v1",
            models: ["deepseek-chat", "deepseek-reasoner"], needsKey: true),
        "mistral": Preset(
            title: "Mistral", kind: .openai, baseURL: "https://api.mistral.ai/v1", models: [], needsKey: true),
        "groq": Preset(
            title: "Groq", kind: .openai, baseURL: "https://api.groq.com/openai/v1", models: [], needsKey: true),
        "ollama": Preset(
            title: "Ollama", kind: .openai, baseURL: "http://localhost:11434/v1", models: [], needsKey: false),
        "lmstudio": Preset(
            title: "LM Studio", kind: .openai, baseURL: "http://localhost:1234/v1", models: [], needsKey: false),
    ]

    // MARK: - Registry

    /// Built-in CLIs plus the APIs in the config file. A config entry with a
    /// built-in id only adds models to that CLI's list.
    static func all(file: ConfigFile = Config.file) -> [Provider] {
        let stored = file.value("providers") as? [String: Any] ?? [:]
        var out = builtIn.map { cli -> Provider in
            var cli = cli
            if let extra = (stored[cli.id] as? [String: Any])?["models"] as? [String] {
                cli.models += extra.filter { !cli.models.contains($0) }
            }
            return cli
        }
        for id in stored.keys.sorted() where !builtIn.contains(where: { $0.id == id }) {
            guard let entry = stored[id] as? [String: Any], let p = Provider(id: id, entry: entry) else { continue }
            out.append(p)
        }
        return out
    }

    static func named(_ id: String, file: ConfigFile = Config.file) -> Provider? {
        all(file: file).first { $0.id == id }
    }

    init(id: String, kind: Kind, baseURL: String? = nil, models: [String], needsKey: Bool) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.models = models
        self.needsKey = needsKey
    }

    init?(id: String, entry: [String: Any]) {
        guard let raw = entry["type"] as? String, let kind = Kind(rawValue: raw), !(kind == .claudeCLI || kind == .codexCLI)
        else { return nil }
        self.init(
            id: id, kind: kind, baseURL: entry["base_url"] as? String,
            models: entry["models"] as? [String] ?? [], needsKey: entry["needs_key"] as? Bool ?? true)
    }

    /// The config file entry.
    var entry: [String: Any] {
        var e: [String: Any] = ["type": kind.rawValue, "models": models]
        if let baseURL { e["base_url"] = baseURL }
        if !needsKey { e["needs_key"] = false }
        return e
    }

    /// Whether this provider can be used now: the CLI is installed, or the
    /// API has its key (or needs none).
    var isReady: Bool {
        switch kind {
        case .claudeCLI: return ToolLocator.find("claude") != nil
        case .codexCLI: return CodexCLI.locate() != nil
        case .anthropic, .openai: return !needsKey || Keychain.hasAPIKey(for: id)
        }
    }
}

/// API keys in the login Keychain, one item per provider. Reading a key
/// may make macOS ask for the login password (after every rebuild of an
/// unsigned app), so the menu and checks only ask whether a key exists;
/// the key itself is read right before a request.
enum Keychain {
    static let service = "io.github.maxim-lipatnikov.debrief.api-key"

    /// Whether a key is stored, without reading it: no password prompt.
    static func hasAPIKey(for provider: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    static func apiKey(for provider: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static func setAPIKey(_ key: String, for provider: String) throws {
        removeAPIKey(for: provider)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
            kSecAttrLabel as String: "Debrief API key (\(provider))",
            kSecValueData as String: Data(key.utf8),
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw LLMError.failed("could not save the key in the Keychain (status \(status))")
        }
    }

    static func removeAPIKey(for provider: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
