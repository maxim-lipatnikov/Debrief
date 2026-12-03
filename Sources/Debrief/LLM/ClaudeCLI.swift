import Foundation

/// Claude through the `claude` command-line tool, billed to the user's
/// Claude subscription. The call is isolated: no tools, no MCP servers, no
/// settings or project files, no saved session, and API-key variables are
/// removed so a stray key never switches billing to the API.
struct ClaudeCLI: LLMBackend {
    let executable: URL
    let model: String
    let effort: String?

    static let defaultModel = "sonnet"
    static let timeout: TimeInterval = 15 * 60

    init(model: String?, effort: String? = nil) throws {
        guard let exe = ToolLocator.find("claude") else {
            throw LLMError.notInstalled("claude CLI (install Claude Code and sign in)")
        }
        executable = exe
        self.model = model ?? Self.defaultModel
        self.effort = effort
    }

    func complete(system: String, prompt: String) async throws -> String {
        var env = ProcessInfo.processInfo.environment
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE"] { env[key] = nil }
        var args = ["-p", "--model", model]
        if let effort { args += ["--effort", effort] }
        args += [
            "--output-format", "json",
            "--tools", "", "--no-session-persistence",
            "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
            "--system-prompt", system,
        ]
        let out = try await Subprocess.run(
            executable, arguments: args, stdin: prompt, environment: env, timeout: Self.timeout)
        return try Self.parse(out)
    }

    static func parse(_ out: Subprocess.Output) throws -> String {
        guard
            let data = out.stdout.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            let detail = out.stderr.isEmpty ? out.stdout : out.stderr
            throw LLMError.failed("claude exited \(out.status): \(detail.prefix(300))")
        }
        let result = json["result"] as? String ?? ""
        if json["is_error"] as? Bool == true || out.status != 0 {
            throw LLMError.failed("claude: \(result.isEmpty ? "exit \(out.status)" : String(result.prefix(300)))")
        }
        return result
    }
}
