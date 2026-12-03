import ArgumentParser
import Foundation

/// Run async work from a synchronous command and wait for it. The menu bar
/// app needs a synchronous main thread, so the root command stays sync.
func runBlocking(_ body: @escaping @Sendable () async throws -> Void) throws {
    final class Box: @unchecked Sendable { var error: Error? }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { try await body() } catch { box.error = error }
        done.signal()
    }
    done.wait()
    if let error = box.error { throw error }
}

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List recent recordings and their processing status."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    @Option(name: .shortAndLong, help: "How many recordings to show.")
    var limit = 20

    func run() throws {
        let sessions = SessionStore.list(root: Config.resolveRoot(cliOverride: out))
        if sessions.isEmpty {
            print("no recordings yet")
            return
        }
        for s in sessions.prefix(limit) {
            var line = "\(s.id)  \(s.status.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0))"
            switch s.status {
            case .done:
                if let path = s.state?.transcript_path { line += " \(path)" }
            case .failed, .processing:
                if let step = s.state?.step { line += " step: \(step)" }
                if let error = s.state?.error { line += " · \(error)" }
            case .new:
                break
            }
            print(line)
        }
    }
}

struct ProcessCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "process",
        abstract: "Transcribe a recording (default: the latest one)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    @Argument(help: "Recording id or a unique suffix of it, e.g. 0959, or \"latest\".")
    var session = "latest"

    @Flag(name: .long, help: "Redo a recording that is already done.")
    var force = false

    func run() throws {
        let target = try SessionStore.resolve(session, root: Config.resolveRoot(cliOverride: out))
        let force = force
        try runBlocking {
            let engine = SpeechEngine()
            let processor = Processor(engine: engine, settings: Config.transcription())
            print("processing \(target.id) ...")
            let path = try await processor.process(target, force: force)
            await engine.release()
            print("✓ \(path.path)")
        }
    }
}

struct PendingCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pending",
        abstract: "Transcribe every recording that is new or failed."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        let todo = SessionStore.list(root: Config.resolveRoot(cliOverride: out))
            .filter { $0.status == .new || $0.status == .failed }
            .reversed()
        if todo.isEmpty {
            print("nothing to do")
            return
        }
        let sessions = Array(todo)
        try runBlocking {
            let engine = SpeechEngine()
            let processor = Processor(engine: engine, settings: Config.transcription())
            var failed = 0
            for session in sessions {
                print("processing \(session.id) ...")
                do {
                    let path = try await processor.process(session, force: true)
                    print("✓ \(path.path)")
                } catch {
                    failed += 1
                    print("✗ \(session.id): \(error)")
                }
            }
            await engine.release()
            if failed > 0 { throw ExitCode(1) }
        }
    }
}
