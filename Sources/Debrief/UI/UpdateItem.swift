import AppKit

/// The update line near the bottom of the menu. Checks on its own (at
/// launch, every few hours, and when the menu opens after an hour), so it
/// always shows the current state: "No Updates Available" (greyed out) or
/// "Update to 0.2.0…".
@MainActor
final class UpdateItem: NSObject {
    enum State {
        case checking
        /// `reason` explains a failed or skipped check, in the tooltip.
        case none(reason: String?)
        case available(Updates.Release)
        case downloading(String)
    }

    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private(set) var state: State = .checking
    private var lastCheck: Date?
    private var timer: Timer?
    private var notified: String?

    /// Set by the app.
    var isRecording: () -> Bool = { false }
    var isProcessing: () -> Bool = { false }
    var onRelaunch: (() -> Void)?

    static let interval: TimeInterval = 6 * 3600
    static let staleAfter: TimeInterval = 3600

    override init() {
        super.init()
        item.target = self
        item.action = #selector(clicked)
        render()
    }

    private var enabled: Bool { Config.file.bool("updates.check") ?? true }

    func start() {
        check()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// Call when the menu opens.
    func refresh() {
        if let last = lastCheck, Date().timeIntervalSince(last) > Self.staleAfter { check() }
        render()
    }

    func check() {
        guard Updates.appBundle != nil else {
            state = .none(reason: "Updates work in the installed Debrief.app.")
            return render()
        }
        guard enabled else {
            state = .none(reason: "Automatic update checks are off (updates.check).")
            return render()
        }
        if case .downloading = state { return }
        lastCheck = Date()
        Task {
            do {
                let release = try await Updates.latest()
                if Updates.isNewer(release.version, than: Updates.current) {
                    state = .available(release)
                    if notified != release.version {
                        notified = release.version
                        notifyUser(title: "Debrief \(release.version) is available", body: "Update from the Debrief menu.")
                    }
                } else {
                    state = .none(reason: nil)
                }
            } catch {
                Log.info("update check failed: \(error)")
                // A known update stays offered when a later check fails.
                if case .available = state {} else { state = .none(reason: "Couldn't check for updates.") }
            }
            render()
        }
    }

    private func render() {
        let version = "Version \(Updates.current)"
        switch state {
        case .checking:
            item.title = "Checking for Updates…"
            item.isEnabled = false
            item.toolTip = version
        case .none(let reason):
            item.title = "No Updates Available"
            item.isEnabled = false
            item.toolTip = [version, reason].compactMap { $0 }.joined(separator: "\n")
        case .available(let release):
            let recording = isRecording()
            item.title = recording ? "Update to \(release.version) After Recording" : "Update to \(release.version)…"
            item.isEnabled = !recording
            item.toolTip = "You have \(Updates.current)."
        case .downloading(let v):
            item.title = "Downloading \(v)…"
            item.isEnabled = false
            item.toolTip = nil
        }
    }

    @objc private func clicked() {
        guard case .available(let release) = state, let app = Updates.appBundle, !isRecording() else { return }
        let alert = NSAlert()
        alert.messageText = "Debrief \(release.version) is available"
        var text = "You have \(Updates.current)."
        let changes = Updates.summary(release.notes)
        if !changes.isEmpty { text += "\n\n" + changes.map { "• \($0)" }.joined(separator: "\n") }
        text += "\n\nDebrief restarts to finish. macOS may ask again for microphone and system audio access."
        if isProcessing() { text += " Processing that is under way continues after the restart." }
        alert.informativeText = text
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Release Notes")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(release, over: app)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    private func install(_ release: Release, over app: URL) {
        state = .downloading(release.version)
        render()
        Task {
            do {
                try await Updates.install(release, over: app)
                if isRecording() {
                    // Never cut a recording short: the new version starts next time.
                    state = .none(reason: "Restart Debrief to finish the update.")
                    render()
                    notifyUser(title: "Debrief \(release.version) is installed", body: "It starts the next time Debrief opens.")
                } else {
                    onRelaunch?()
                }
            } catch {
                state = .available(release)
                render()
                let alert = NSAlert()
                alert.messageText = "Couldn't update Debrief"
                alert.informativeText = "\(error)\n\nYou can also install the new version with the command on the Debrief page on GitHub."
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Open GitHub")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(Updates.page) }
            }
        }
    }

    typealias Release = Updates.Release
}

/// The standard About window: icon, name, version, a line about the app, a
/// link to the repository and the copyright from Info.plist.
@MainActor
enum About {
    static func show() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let credits = NSMutableAttributedString(
            string: "Records your meetings and turns them into transcripts and recaps.\n\n",
            attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        credits.append(
            NSAttributedString(
                string: "github.com/\(Updates.repo)", attributes: [.font: font, .link: Updates.page]))
        credits.addAttribute(.paragraphStyle, value: center, range: NSRange(location: 0, length: credits.length))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .applicationVersion: Updates.current,
            // Empty: no build number in brackets after the version.
            .version: "",
        ])
    }
}
