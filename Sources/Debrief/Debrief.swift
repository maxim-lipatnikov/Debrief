import AppKit
import ArgumentParser
import Foundation

@main
struct Debrief: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "debrief",
        abstract: "Menu bar meeting recorder. Records the microphone and system audio as two tracks.",
        subcommands: [Run.self, ListCommand.self, ProcessCommand.self, PendingCommand.self, ConfigCommand.self, UpdateCommand.self, Doctor.self],
        defaultSubcommand: Run.self
    )
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the menu bar app (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        // ArgumentParser invokes run() on the main thread; promote that fact
        // to the type system so AppKit calls are cleanly isolated.
        try MainActor.assumeIsolated { try runMain() }
    }

    /// A menu bar app has no visible main menu, but text fields get ⌘V, ⌘C,
    /// ⌘X, ⌘A and ⌘Z only through the Edit menu's key equivalents.
    @MainActor
    static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        let items: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Undo", Selector(("undo:")), "z", .command),
            ("Redo", Selector(("redo:")), "z", [.command, .shift]),
            ("Cut", #selector(NSText.cut(_:)), "x", .command),
            ("Copy", #selector(NSText.copy(_:)), "c", .command),
            ("Paste", #selector(NSText.paste(_:)), "v", .command),
            ("Select All", #selector(NSText.selectAll(_:)), "a", .command),
        ]
        for (title, action, key, modifiers) in items {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem(title: "Debrief", action: nil, keyEquivalent: ""))
        main.addItem(editItem)
        return main
    }

    @MainActor
    private func runMain() throws {
        let root = Config.resolveRoot(cliOverride: out)

        // Permissions prompt on first recording, so warnings at startup are
        // informational. A hard failure (unwritable recordings folder) is
        // surfaced as a notification, since a Finder launch has no terminal.
        let checks = DoctorReport.run(recordingsRoot: root)
        if !DoctorReport.allOK(checks) {
            Log.error("startup checks failed")
            DoctorReport.print(checks)
            notifyUser(title: "Debrief can't start", body: "Run `debrief doctor` for details.")
            throw ExitCode(1)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = Self.editMenu()
        Notifier.start()

        let controller = AppController(root: root)

        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            Log.info("shutting down")
            MainActor.assumeIsolated { controller.shutdown() }
        }
        sigint.resume()
        signal(SIGINT, SIG_IGN)

        Log.info("debrief up · recordings → \(root.path)")
        app.run()
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and the recordings folder."
    )

    func run() throws {
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    private let root: URL
    private let menuBar = MenuBarController()
    private let processing = ProcessingQueue()
    private var session: RecordingSession?
    private var captureStatus = RecordingSession.CaptureStatus.allHealthy
    private var ticker: Timer?
    private var processingNow = false
    private var processingStatus = ProcessingQueue.Status.idle

    init(root: URL) {
        self.root = root
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onToggleMute = { [weak self] in self?.toggleMute() }
        menuBar.onOpenFolder = { [weak self] in self?.openFolder() }
        menuBar.onToggleLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin() }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        menuBar.onResultSeen = { [weak self] in
            guard let self else { return }
            switch self.processingStatus {
            case .failed, .done: self.showProcessing(.idle)
            case .idle, .processing: break
            }
        }
        menuBar.update(.idle)
        menuBar.updateLaunchAtLogin(LaunchAtLogin.state)
        menuBar.settings.recordingsRoot = { [root] in root }
        menuBar.settings.isRecording = { [weak self] in self?.session != nil }
        menuBar.settings.onProcess = { [weak self] dir, plan in
            Task { [processing = self?.processing] in await processing?.enqueue(dir, plan: plan, manual: true) }
        }
        menuBar.settings.onRelaunch = { [weak self] in self?.relaunch() }
        menuBar.updates.isRecording = { [weak self] in self?.session != nil }
        menuBar.updates.isProcessing = { [weak self] in self?.processingNow == true }
        menuBar.updates.onRelaunch = { [weak self] in self?.relaunch() }
        menuBar.updates.start()

        Task { [processing, root] in
            await processing.setStatusHandler { status in
                Task { @MainActor [weak self] in self?.showProcessing(status) }
            }
            await processing.resumePending(root: root)
        }
    }

    /// Stop any live session cleanly (finalizing files) and exit.
    func shutdown() {
        stopSession()
        NSApp.terminate(nil)
    }

    private func toggle() {
        if session == nil {
            startSession()
        } else {
            stopSession()
        }
    }

    /// Mute or unmute the user's own track for the rest of this recording.
    /// Each new recording starts unmuted.
    private func toggleMute() {
        guard let session else { return }
        session.setMicMuted(!session.micMuted)
        refreshMenu()
    }

    private func startSession() {
        do {
            let newSession = try RecordingSession(root: root)
            newSession.onStatus = { [weak self] status in
                self?.captureStatus = status
                self?.refreshMenu()
            }
            newSession.onDegraded = { kind in
                // The session fires this once per degradation episode, so the
                // user gets one notification, not one per watchdog tick.
                notifyUser(
                    title: "\(kind.label.capitalized) capture lost",
                    body: "Recovery failed; the recording will be marked incomplete."
                )
            }
            try newSession.start()
            session = newSession
            captureStatus = .allHealthy
            Log.info("● recording → \(newSession.dir.path)")
        } catch {
            Log.error("recording start failed: \(error)")
            notifyUser(title: "Recording failed", body: "\(error)")
            return
        }

        refreshMenu()
        updateTicker()
    }

    /// A one-second timer while recording or processing, so the elapsed
    /// times count up. Explicitly .common so they keep updating while the
    /// menu is open (event-tracking run-loop mode).
    private func updateTicker() {
        let needed = session != nil || processingNow
        if needed, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshMenu()
                    self?.renderProcessing()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !needed {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private func stopSession() {
        guard let session else { return }
        let result = session.stop()
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        Log.info("○ stopped · \(elapsed) · \(result.status.rawValue) · \(session.dir.path)")
        self.session = nil
        captureStatus = .allHealthy
        updateTicker()
        menuBar.update(.idle)

        switch result.status {
        case .complete, .recovered:
            // A recovered capture resumed by itself; meta.json records the gap.
            break
        case .incomplete:
            notifyUser(
                title: "Recording incomplete",
                body: "Part of the session was not captured; see meta.json."
            )
        }
        let dir = result.dir
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("meta.json").path) else {
            notifyUser(
                title: "Recording lost",
                body: "The recording folder was deleted while recording, so there is nothing to process.")
            return
        }
        guard dir == session.dir else {
            notifyUser(
                title: "Recording folder moved",
                body: "It was moved to \(dir.path) while recording. Put it back to process it.", open: dir)
            return
        }
        Task { [processing] in await processing.enqueue(dir) }
    }

    private func showProcessing(_ status: ProcessingQueue.Status) {
        processingStatus = status
        if case .processing = status { processingNow = true } else { processingNow = false }
        renderProcessing()
        updateTicker()
    }

    private func renderProcessing() {
        let result: Bool
        let icon: MenuBarIcon
        switch processingStatus {
        case .idle: (result, icon) = (false, .idle)
        case .processing: (result, icon) = (false, .processing)
        case .failed: (result, icon) = (true, .failed)
        // A success needs no badge: the menu line and the notification say it.
        case .done: (result, icon) = (true, .idle)
        }
        menuBar.updateProcessing(StatusText.processing(processingStatus), result: result, icon: icon)
    }

    /// Rebuild the menu presentation from capture status plus elapsed time.
    private func refreshMenu() {
        guard let session else { return }
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        let display: MenuBarController.Display
        switch captureStatus.display {
        case .healthy:
            display = .recording(elapsed: elapsed)
        case .recovering(let kind):
            display = .recovering(track: kind.label, elapsed: elapsed)
        case .degraded(let kind):
            display = .degraded(track: kind.label, elapsed: elapsed)
        }
        menuBar.update(display, signalWarning: captureStatus.signalWarning, micMuted: session.micMuted)
    }

    /// Start a fresh copy of the app once this one has quit.
    private func relaunch() {
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else {
            notifyUser(title: "Debrief", body: "Restart Debrief to use the new recordings folder.")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait until this process is gone, or `open` would just bring it forward.
        process.arguments = [
            "-c", "while kill -0 \"$2\" 2>/dev/null; do sleep 0.2; done; open \"$1\"", "sh", bundle,
            String(ProcessInfo.processInfo.processIdentifier),
        ]
        try? process.run()
        shutdown()
    }

    private func openFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    private func toggleLaunchAtLogin() {
        do {
            try LaunchAtLogin.toggle()
        } catch {
            Log.error("launch at login: \(error)")
            notifyUser(title: "Launch at login failed", body: "\(error)")
        }
        menuBar.updateLaunchAtLogin(LaunchAtLogin.state)
    }

    private static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
