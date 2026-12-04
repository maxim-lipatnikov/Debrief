import AppKit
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
                if let path = s.state?.recap_path ?? s.state?.enhanced_path ?? s.state?.transcript_path {
                    line += " \(path)"
                }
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

extension Step: ExpressibleByArgument {}

struct ProcessCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "process",
        abstract: "Run the pipeline for a recording (default: the latest one).",
        discussion: """
            Steps: transcribe (local speech recognition), enhance (language model \
            cleanup) and recap (a short summary), the last two if enabled. Without \
            options, runs whatever has not finished yet.

            Examples:
              debrief process                       latest recording
              debrief process 0959 --force          redo every enabled step
              debrief process 0959 --only enhance   just the enhance step
            """
    )

    @Option(name: .long, help: "Another recordings root, e.g. test data; outputs then stay in each recording's folder.")
    var out: String?

    @Argument(help: "Recording id or a unique suffix of it, e.g. 0959, or \"latest\".")
    var session = "latest"

    @Option(name: .long, help: "Run only this step: transcribe, enhance or recap.")
    var only: Step?

    @Option(name: .long, help: "Run this step and the enabled steps after it.")
    var from: Step?

    @Flag(name: .long, help: "Redo every enabled step, even finished ones.")
    var force = false

    func validate() throws {
        if [only != nil, from != nil, force].filter({ $0 }).count > 1 {
            throw ValidationError("use only one of --only, --from and --force")
        }
    }

    var plan: Plan {
        if let only { return .only(only) }
        if let from { return .from(from) }
        return force ? .force : .auto
    }

    func run() throws {
        let target = try SessionStore.resolve(session, root: Config.resolveRoot(cliOverride: out))
        let plan = plan
        try runBlocking {
            let engine = SpeechEngine()
            let processor = Processor.configured(engine: engine, inRecordingFolders: out != nil)
            print("processing \(target.id) ...")
            let outcome = try await processor.process(target, plan: plan)
            await engine.release()
            printOutcome(outcome)
        }
    }
}

func printOutcome(_ outcome: Processor.Outcome) {
    if outcome.ran.isEmpty { print("already done (use --force to redo)") }
    if let path = outcome.transcript { print("✓ transcript: \(path.path)") }
    if let path = outcome.enhanced {
        let note = outcome.keptOriginal > 0 ? " (\(outcome.keptOriginal) line(s) left as recognized)" : ""
        print("✓ enhanced:   \(path.path)\(note)")
    }
    if let path = outcome.recap { print("✓ recap:      \(path.path)") }
}

struct PendingCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pending",
        abstract: "Finish every recording that is new or failed."
    )

    @Option(name: .long, help: "Another recordings root, e.g. test data; outputs then stay in each recording's folder.")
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
            let processor = Processor.configured(engine: engine, inRecordingFolders: out != nil)
            var failed = 0
            for session in sessions {
                print("processing \(session.id) ...")
                do {
                    printOutcome(try await processor.process(session, plan: .auto))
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

struct UpdateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Check for a new version of Debrief and install it."
    )

    @Flag(name: .long, help: "Only check; do not install.")
    var check = false

    func run() throws {
        let checkOnly = check
        try runBlocking {
            let current = Updates.current
            let release = try await Updates.latest()
            guard Updates.isNewer(release.version, than: current) else {
                print("Debrief \(current) is up to date.")
                return
            }
            print("Debrief \(release.version) is available (you have \(current)).")
            for line in Updates.summary(release.notes) { print("  • \(line)") }
            if checkOnly { return }
            guard let app = Updates.appBundle else {
                throw ValidationError("run this through the installed `debrief` command")
            }
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: Updates.bundleID)
                .filter { $0.processIdentifier != getpid() }
            if !others.isEmpty {
                print("Debrief is running: click Update to \(release.version)… in its menu, or quit it and run this again.")
                return
            }
            print("Installing…")
            try await Updates.install(release, over: app)
            print("Installed \(release.version). Starting Debrief.")
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [app.path]
            try open.run()
        }
    }
}
