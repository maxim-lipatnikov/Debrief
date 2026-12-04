import AppKit

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    /// What the menu communicates about capture. Recovering and degraded are
    /// distinct from healthy recording so a user glancing mid-meeting can see
    /// that something happened; elapsed time stays visible in every recording
    /// state.
    enum Display: Equatable {
        case idle
        case recording(elapsed: String)
        case recovering(track: String, elapsed: String)
        case degraded(track: String, elapsed: String)
    }

    private let statusItem: NSStatusItem
    private let stateLabel: NSMenuItem
    private let warningLabel: NSMenuItem
    private let processingLabel: NSMenuItem
    private let launchAtLoginItem: NSMenuItem
    private let toggleItem: NSMenuItem
    let settings = SettingsMenu()
    let updates = UpdateItem()

    var onToggle: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onToggleLaunchAtLogin: (() -> Void)?
    var onQuit: (() -> Void)?
    /// Called when the menu closes after showing a result (done or failed).
    var onResultSeen: (() -> Void)?

    /// The recording line (nil when not recording) and the processing line.
    /// When only one of them has something to say, it takes the top line.
    private var recordingLine: String?
    private var processingLine: String?
    private var processingResult = false
    private var resultSeen = false

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.autoenablesItems = false

        stateLabel = NSMenuItem(title: "Idle", action: nil, keyEquivalent: "")
        stateLabel.isEnabled = false
        menu.addItem(stateLabel)

        warningLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        warningLabel.isEnabled = false
        warningLabel.isHidden = true
        menu.addItem(warningLabel)

        processingLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        processingLabel.isEnabled = false
        processingLabel.isHidden = true
        menu.addItem(processingLabel)

        menu.addItem(.separator())

        toggleItem = NSMenuItem(
            title: "Start Recording",
            action: #selector(toggleClicked),
            keyEquivalent: "r"
        )
        menu.addItem(toggleItem)
        menu.addItem(settings.recent)

        let openFolder = NSMenuItem(
            title: "Open Recordings Folder",
            action: #selector(openFolderClicked),
            keyEquivalent: "o"
        )
        menu.addItem(openFolder)
        menu.addItem(settings.changeRecordings)
        menu.addItem(settings.echo)

        menu.addItem(.separator())
        settings.stepItems.forEach(menu.addItem)
        menu.addItem(.separator())
        settings.generalItems.forEach(menu.addItem)
        menu.addItem(.separator())

        launchAtLoginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(launchAtLoginClicked),
            keyEquivalent: ""
        )
        menu.addItem(launchAtLoginItem)
        menu.addItem(updates.item)
        let about = NSMenuItem(title: "About Debrief", action: #selector(aboutClicked), keyEquivalent: "")
        menu.addItem(about)

        let quit = NSMenuItem(
            title: "Quit Debrief",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        super.init()
        for item in [toggleItem, openFolder, launchAtLoginItem, about, quit] {
            item.target = self
        }

        menu.delegate = self
        statusItem.menu = menu

        if let button = statusItem.button {
            let image = Self.menuBarImage()
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect capture state in the icon tint and menu item titles. The menu
    /// bar shows only the icon (red while healthy, orange while capture is
    /// recovering or lost); the elapsed counter lives in the menu's state
    /// label. Call once a second while recording and on every status change.
    /// `signalWarning` is a secondary diagnostic (exact digital silence on a
    /// track that is still delivering callbacks) — its own line, never the
    /// same visual state as stopped callbacks.
    func update(_ display: Display, signalWarning: Bool = false) {
        switch display {
        case .idle:
            recordingLine = nil
            toggleItem.title = "Start Recording"
            statusItem.button?.contentTintColor = nil
        case .recording(let elapsed):
            recordingLine = "● Recording · \(elapsed)"
            toggleItem.title = "Stop Recording"
            statusItem.button?.contentTintColor = .systemRed
        case .recovering(let track, let elapsed):
            recordingLine = "↻ Reconnecting \(track) · \(elapsed)"
            toggleItem.title = "Stop Recording"
            statusItem.button?.contentTintColor = .systemOrange
        case .degraded(let track, let elapsed):
            recordingLine = "⚠ \(track.capitalized) capture lost · \(elapsed)"
            toggleItem.title = "Stop Recording"
            statusItem.button?.contentTintColor = .systemOrange
        }
        let warn = signalWarning && display != .idle
        warningLabel.title = warn ? "△ System audio silent" : ""
        warningLabel.isHidden = !warn
        layoutStatus()
    }

    /// Show transcription progress or its result as a second status line; nil
    /// hides it. Independent of recording: a new recording can run while the
    /// previous one is transcribed.
    func updateProcessing(_ text: String?, result: Bool = false) {
        processingLine = text
        processingResult = result && text != nil
        layoutStatus()
    }

    private func layoutStatus() {
        if let recordingLine {
            stateLabel.title = recordingLine
            processingLabel.title = processingLine ?? ""
            processingLabel.isHidden = processingLine == nil
        } else {
            stateLabel.title = processingLine ?? "Idle"
            processingLabel.isHidden = true
        }
    }

    /// Show the launch-at-login state as a checkmark; hidden when not
    /// running from the app bundle.
    func updateLaunchAtLogin(_ state: LaunchAtLogin.State) {
        launchAtLoginItem.isHidden = state == .unavailable
        launchAtLoginItem.state = state == .enabled ? .on : .off
    }

    // Inlined so the menu bar icon needs no resource lookup and also works
    // from a bare `swift run` binary.
    private static let iconSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18" \
        stroke="#000000" stroke-width="1.745" stroke-linecap="round">\
        <line x1="1.038" y1="7.154" x2="1.038" y2="10.846"/>\
        <line x1="3.692" y1="4.846" x2="3.692" y2="13.154"/>\
        <line x1="6.346" y1="6.000" x2="6.346" y2="12.000"/>\
        <line x1="9.000" y1="2.308" x2="9.000" y2="15.692"/>\
        <line x1="11.654" y1="4.385" x2="11.654" y2="13.615"/>\
        <line x1="14.308" y1="3.231" x2="14.308" y2="14.769"/>\
        <line x1="16.962" y1="7.154" x2="16.962" y2="10.846"/>\
        </svg>
        """

    private static func menuBarImage() -> NSImage? {
        guard let data = iconSVG.data(using: .utf8),
            let image = NSImage(data: data)
        else { return nil }
        // Menu bar status icons are nominally 18pt tall.
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        settings.refresh()
        updates.refresh()
    }

    // A result stays until the menu has been opened and closed with it shown.
    func menuWillOpen(_ menu: NSMenu) {
        resultSeen = processingResult
    }

    func menuDidClose(_ menu: NSMenu) {
        guard resultSeen else { return }
        resultSeen = false
        onResultSeen?()
    }

    @objc private func aboutClicked() { About.show() }

    @objc private func toggleClicked() { onToggle?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func launchAtLoginClicked() { onToggleLaunchAtLogin?() }
    @objc private func quitClicked() { onQuit?() }
}
