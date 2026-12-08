import Foundation
import Testing

@testable import Debrief

@Suite struct ProviderTests {
    func tempConfig(_ json: String) throws -> ConfigFile {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        return ConfigFile(url: url)
    }

    @Test func builtInCLIsAndConfiguredAPIs() throws {
        let file = try tempConfig("""
            {"providers": {
              "claude-cli": {"models": ["opus", "claude-opus-5-5"]},
              "local": {"type": "openai", "base_url": "http://localhost:11434/v1", "models": ["qwen3"], "needs_key": false},
              "broken": {"type": "claude-cli"}
            }}
            """)
        let all = Provider.all(file: file)
        #expect(all.map(\.id) == ["claude-cli", "codex-cli", "local"])
        #expect(all[0].models == ["opus", "sonnet", "haiku", "claude-opus-5-5"])
        #expect(all[2].kind == .openai && !all[2].needsKey && all[2].models == ["qwen3"])
        #expect(Provider(id: "local", entry: all[2].entry) == all[2])
    }

    @Test func apiBackendsNeedAModelAndUseTheBaseURL() throws {
        let file = try tempConfig("""
            {"providers": {"local": {"type": "openai", "base_url": "http://localhost:11434/v1", "needs_key": false}}}
            """)
        #expect(throws: LLMError.self) { try LLM.backend(for: ModelSpec(backend: "local", model: nil), file: file) }
        let backend = try LLM.backend(for: ModelSpec(backend: "local", model: "qwen3"), file: file)
        let api = try #require(backend as? OpenAICompatibleAPI)
        #expect(api.baseURL.absoluteString == "http://localhost:11434/v1" && api.keyName == nil)
        // A custom API has no effort levels.
        #expect(throws: LLMError.self) {
            try LLM.backend(for: ModelSpec(backend: "local", model: "qwen3"), effort: "low", file: file)
        }
    }

    @Test func requestBodies() {
        let a = AnthropicAPI.body(model: "claude-opus-5-5", effort: "high", system: "S", prompt: "P")
        #expect(a["system"] as? String == "S" && a["stream"] as? Bool == true)
        #expect((a["output_config"] as? [String: String])?["effort"] == "high")
        #expect(a["fallbacks"] as? String == "default")
        #expect(AnthropicAPI.body(model: "claude-haiku-5-5", effort: nil, system: "S", prompt: "P")["fallbacks"] == nil)

        let openai = URL(string: "https://api.openai.com/v1")!
        let o = OpenAICompatibleAPI.body(model: "m", effort: nil, system: "S", prompt: "P", baseURL: openai)
        let roles = (o["messages"] as? [[String: String]])?.map { $0["role"] ?? "" }
        #expect(roles == ["system", "user"] && o["reasoning_effort"] == nil)
        #expect(OpenAICompatibleAPI.body(model: "m", effort: "low", system: "S", prompt: "P", baseURL: openai)["reasoning_effort"] as? String == "low")
        let router = OpenAICompatibleAPI.body(
            model: "m", effort: "high", system: "S", prompt: "P", baseURL: URL(string: "https://openrouter.ai/api/v1")!)
        #expect((router["reasoning"] as? [String: String])?["effort"] == "high" && router["reasoning_effort"] == nil)
    }

    @Test func effortLevelsArePerProvider() {
        let ids = Dictionary(uniqueKeysWithValues: Provider.builtIn.map { ($0.id, $0.efforts) })
        #expect(ids["claude-cli"]?.last == "max")
        #expect(ids["codex-cli"]?.first == "minimal" && ids["codex-cli"]?.contains("max") == false)
        #expect(Provider.presets["openrouter"]?.efforts == ["low", "medium", "high"])
        #expect(Provider.presets["deepseek"]?.efforts == [])
    }

    @Test func codexArgumentsAreIsolated() {
        let args = CodexCLI.arguments(model: "gpt-5", effort: "xhigh", answer: URL(fileURLWithPath: "/tmp/a.md"))
        #expect(args.first == "exec" && args.last == "-")
        #expect(args.contains("model_reasoning_effort=\"xhigh\"") && args.contains("--ignore-user-config"))
        #expect(args.contains("read-only"))
        #expect(CodexCLI.input(system: "S", prompt: "P") == "S\n\n---\n\nP")
    }

    @Test func cliEnvironmentHasNoAPIKeys() {
        setenv("OPENAI_API_KEY", "x", 1)
        defer { unsetenv("OPENAI_API_KEY") }
        let env = LLM.cliEnvironment()
        #expect(LLM.apiKeyVariables.allSatisfy { env[$0] == nil })
    }

    @Test func apiErrorMessage() {
        #expect(HTTPModel.errorMessage(#"{"error":{"message":"invalid x-api-key"}}"#) == "invalid x-api-key")
        #expect(HTTPModel.errorMessage("Bad Gateway") == "Bad Gateway")
    }

    @MainActor @Test func recentRecordingTitles() {
        #expect(RecentRecordings.date("2026.12.03-0959") == "Dec 3, 09:59")
        #expect(RecentRecordings.date("odd") == "odd")
        var state = ProcessingState(status: .done, updated_at: "", transcript_path: nil)
        state.fields = ["title": "Weekly Sync"]
        let dir = URL(fileURLWithPath: "/tmp/2026.12.03-0959")
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "checkmark.circle", text: "Dec 3, 09:59 · Weekly Sync"))
        state.status = .failed
        state.step = "recap"
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "exclamationmark.triangle", text: "Dec 3, 09:59 · Recap failed"))
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: nil)) == StatusLine(symbol: "tray", text: "Dec 3, 09:59 · Not processed"))
        state.error = "timed out after 600 s\nmore"
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "exclamationmark.triangle", text: "Dec 3, 09:59 · Recap failed: Timed out after 600 s"))
        state.status = .processing
        state.step = "transcribe"
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "clock", text: "Dec 3, 09:59 · Transcribing"))
        state.step = "recap"
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "clock", text: "Dec 3, 09:59 · Writing recap"))
        state.status = .done
        state.fields = nil
        #expect(RecentRecordings.title(SessionInfo(id: "2026.12.03-0959", dir: dir, state: state)) == StatusLine(symbol: "checkmark.circle", text: "Dec 3, 09:59 · Processed"))
    }

    @MainActor @Test func redoItemsFollowEnabledSteps() {
        func titles(_ e: Bool, _ r: Bool) -> [String] { RecentRecordings.redoItems(enhance: e, recap: r).map(\.1) }
        #expect(titles(true, true) == ["Redo Transcript + Enhance + Recap", "Redo Enhance + Recap", "Redo Recap"])
        #expect(titles(false, true) == ["Redo Transcript + Recap", "Redo Recap"])
        #expect(titles(true, false) == ["Redo Transcript + Enhance", "Redo Enhance"])
        #expect(titles(false, false) == ["Redo Transcript"])
    }
}
