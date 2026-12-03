import Foundation

/// A text-in, text-out language model. Only transcript text is ever sent;
/// audio never leaves the Mac.
protocol LLMBackend: Sendable {
    func complete(system: String, prompt: String) async throws -> String
}

/// A model reference written as `backend:model`, e.g. `claude-cli:sonnet`.
/// The model part is optional; without it the backend's default is used.
struct ModelSpec: Equatable, Sendable, CustomStringConvertible {
    let backend: String
    let model: String?

    init(backend: String, model: String?) {
        self.backend = backend
        self.model = model
    }

    init(parsing raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
        guard let backend = parts.first, !backend.isEmpty else { throw LLMError.badSpec(raw) }
        self.backend = backend.lowercased()
        self.model = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
    }

    var description: String { model.map { "\(backend):\($0)" } ?? backend }
}

enum LLMError: Error, CustomStringConvertible {
    case badSpec(String)
    case unknownBackend(String)
    case notInstalled(String)
    case failed(String)
    case timedOut(String)
    case badEffort(String)

    var description: String {
        switch self {
        case .badSpec(let s): return "\"\(s)\" is not a model; write it as backend:model, e.g. claude-cli:sonnet"
        case .unknownBackend(let b):
            return "unknown model backend \"\(b)\" (available: \(LLM.backends.joined(separator: ", ")))"
        case .notInstalled(let what): return "\(what) not found"
        case .failed(let msg): return "model call failed: \(msg)"
        case .timedOut(let what): return "\(what) did not answer in time"
        case .badEffort(let e):
            return "effort \"\(e)\" is not one of \(LLM.efforts.joined(separator: ", "))"
        }
    }
}

enum LLM {
    static let backends = ["claude-cli"]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    static func backend(for spec: ModelSpec, effort: String? = nil) throws -> any LLMBackend {
        let effort = effort?.lowercased()
        if let effort, !efforts.contains(effort) { throw LLMError.badEffort(effort) }
        switch spec.backend {
        case "claude-cli": return try ClaudeCLI(model: spec.model, effort: effort)
        default: throw LLMError.unknownBackend(spec.backend)
        }
    }
}

/// Locate a command-line tool. Apps launched from Finder get a minimal PATH,
/// so the usual install locations are searched as well.
enum ToolLocator {
    static func find(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fromEnv = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = [
            "\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.npm-global/bin", "\(home)/.bun/bin",
        ]
        for dir in fromEnv + extra {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

/// Runs a command with stdin from a string, collecting stdout and stderr via
/// temporary files (no pipe buffers to deadlock on), with a timeout.
enum Subprocess {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    static func run(
        _ executable: URL, arguments: [String], stdin: String,
        environment: [String: String], timeout: TimeInterval
    ) async throws -> Output {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("debrief-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let inURL = work.appendingPathComponent("stdin")
        let outURL = work.appendingPathComponent("stdout")
        let errURL = work.appendingPathComponent("stderr")
        try Data(stdin.utf8).write(to: inURL)
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // An empty working directory: nothing for the tool to pick up as project context.
        let cwd = work.appendingPathComponent("cwd", isDirectory: true)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        process.currentDirectoryURL = cwd
        process.standardInput = try FileHandle(forReadingFrom: inURL)
        process.standardOutput = try FileHandle(forWritingTo: outURL)
        process.standardError = try FileHandle(forWritingTo: errURL)

        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                cont.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
        let out = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        if process.terminationReason == .uncaughtSignal, status == SIGTERM {
            throw LLMError.timedOut(executable.lastPathComponent)
        }
        return Output(status: status, stdout: out, stderr: err)
    }
}
