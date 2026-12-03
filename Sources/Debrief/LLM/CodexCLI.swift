import Foundation

/// OpenAI models through the `codex` command-line tool, billed to the
/// user's ChatGPT subscription. Like `ClaudeCLI`, the call is isolated: a
/// read-only sandbox in an empty folder, none of the user's Codex settings,
/// rules or MCP servers, no saved session, and API-key variables removed so
/// a stray key never switches billing to the API.
struct CodexCLI: LLMBackend {
    let executable: URL
    /// nil: Codex's default model.
    let model: String?
    let effort: String?

    static let timeout: TimeInterval = 15 * 60

    /// `codex` on the PATH (npm, Homebrew). The binary inside Codex.app is
    /// not used: macOS allows it to run only from the app itself.
    static func locate() -> URL? { ToolLocator.find("codex") }

    init(model: String?, effort: String? = nil) throws {
        guard let exe = Self.locate() else {
            throw LLMError.notInstalled("codex CLI (npm install -g @openai/codex, then codex login)")
        }
        executable = exe
        self.model = model
        // Codex's levels end at xhigh.
        self.effort = effort == "max" ? "xhigh" : effort
    }

    func complete(system: String, prompt: String) async throws -> String {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("debrief-codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let answer = work.appendingPathComponent("answer.md")

        let out = try await Subprocess.run(
            executable, arguments: Self.arguments(model: model, effort: effort, answer: answer),
            stdin: Self.input(system: system, prompt: prompt), environment: LLM.cliEnvironment(),
            timeout: Self.timeout)
        let text = (try? String(contentsOf: answer, encoding: .utf8)) ?? ""
        guard out.status == 0, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let detail = out.stderr.isEmpty ? out.stdout : out.stderr
            throw LLMError.failed("codex exited \(out.status): \(detail.suffix(300))")
        }
        return text
    }

    static func arguments(model: String?, effort: String?, answer: URL) -> [String] {
        var args = ["exec"]
        if let model { args += ["--model", model] }
        if let effort { args += ["-c", "model_reasoning_effort=\"\(effort)\""] }
        args += [
            "--ignore-user-config", "--ignore-rules", "--ephemeral",
            "--sandbox", "read-only", "--skip-git-repo-check", "--color", "never",
            "--output-last-message", answer.path,
            "-",  // the prompt comes on stdin
        ]
        return args
    }

    /// Codex has no separate system prompt: the instructions go first.
    static func input(system: String, prompt: String) -> String {
        "\(system)\n\n---\n\n\(prompt)"
    }
}
