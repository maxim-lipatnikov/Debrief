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
    private let muteItem: NSMenuItem
    let settings = SettingsMenu()
    let updates = UpdateItem()

    var onToggle: (() -> Void)?
    var onToggleMute: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onToggleLaunchAtLogin: (() -> Void)?
    var onQuit: (() -> Void)?
    /// Called when the menu closes after showing a result (done or failed).
    var onResultSeen: (() -> Void)?

    /// The recording line (nil when not recording) and the processing line.
    /// When only one of them has something to say, it takes the top line.
    private var recordingLine: StatusLine?
    private var processingLine: StatusLine?
    private var processingResult = false
    private var processingIcon = MenuBarIcon.idle
    private var resultSeen = false
    private var micMuted = false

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

        // Shown only while recording.
        muteItem = NSMenuItem(
            title: "Mute Microphone",
            action: #selector(muteClicked),
            keyEquivalent: "m"
        )
        muteItem.isHidden = true
        menu.addItem(muteItem)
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
        for item in [toggleItem, muteItem, openFolder, launchAtLoginItem, about, quit] {
            item.target = self
        }

        // Every top-level item gets an SF Symbol: macOS adds an image column
        // to any block where one item has an image, so icons must be on all
        // items or none for the text to line up. Toggle and mute set theirs
        // in `update`, since they change with state; Transcribe, Enhance and
        // Recap get theirs from `SettingsMenu`.
        let symbols: [(NSMenuItem, String)] =
            [
                (settings.recent, "clock"), (openFolder, "folder"),
                (settings.changeRecordings, "folder.badge.gearshape"),
                (settings.echo, "waveform.badge.minus"),
            ]
            + Array(zip(settings.generalItems, ["pencil", "doc.text"]))
            + [
                (launchAtLoginItem, "power"), (updates.item, "arrow.down.circle"),
                (about, "info.circle"), (quit, "xmark.circle"),
            ]
        for (item, name) in symbols {
            item.setSymbol(name)
        }
        warningLabel.setSymbol("speaker.slash")

        menu.delegate = self
        statusItem.menu = menu

        if let button = statusItem.button {
            button.image = MenuBarIcon.idle.image
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect capture state in the menu item titles. The menu bar shows only
    /// the icon (see `MenuBarIcon`); the elapsed counter lives in the menu's
    /// state label. Call once a second while recording and on every status change.
    /// `signalWarning` is a secondary diagnostic (exact digital silence on a
    /// track that is still delivering callbacks) — its own line, never the
    /// same visual state as stopped callbacks.
    func update(_ display: Display, signalWarning: Bool = false, micMuted: Bool = false) {
        self.micMuted = micMuted && display != .idle
        muteItem.isHidden = display == .idle
        muteItem.title = self.micMuted ? "Unmute Microphone" : "Mute Microphone"
        // Toggle and mute symbols show what the click does, like the title.
        muteItem.setSymbol(self.micMuted ? "mic" : "mic.slash")
        toggleItem.setSymbol(display == .idle ? "record.circle" : "stop.circle")
        switch display {
        case .idle:
            recordingLine = nil
            toggleItem.title = "Start Recording"
        case .recording(let elapsed):
            recordingLine = StatusLine(symbol: "circle.fill", text: "Recording · \(elapsed)")
            toggleItem.title = "Stop Recording"
        case .recovering(let track, let elapsed):
            recordingLine = StatusLine(
                symbol: "arrow.triangle.2.circlepath", text: "Reconnecting \(track) · \(elapsed)")
            toggleItem.title = "Stop Recording"
        case .degraded(let track, let elapsed):
            recordingLine = StatusLine(
                symbol: StatusText.failedSymbol, text: "\(track.capitalized) capture lost · \(elapsed)")
            toggleItem.title = "Stop Recording"
        }
        let warn = signalWarning && display != .idle
        warningLabel.title = warn ? "System audio silent" : ""
        warningLabel.isHidden = !warn
        layoutStatus()
    }

    /// Show transcription progress or its result as a second status line; nil
    /// hides it. Independent of recording: a new recording can run while the
    /// previous one is transcribed.
    func updateProcessing(_ line: StatusLine?, result: Bool = false, icon: MenuBarIcon = .idle) {
        processingLine = line
        processingResult = result && line != nil
        processingIcon = icon
        layoutStatus()
    }

    private func layoutStatus() {
        // Recording outranks processing, which outranks a failure. A muted
        // recording gets its own icon so a glance says "unmute me".
        let recordingIcon: MenuBarIcon = micMuted ? .muted : .recording
        statusItem.button?.image = (recordingLine != nil ? recordingIcon : processingIcon).image
        if let recordingLine {
            show(recordingLine, in: stateLabel)
            if let processingLine { show(processingLine, in: processingLabel) }
            processingLabel.isHidden = processingLine == nil
        } else {
            show(processingLine ?? StatusLine(symbol: "circle.dashed", text: "Idle"), in: stateLabel)
            processingLabel.isHidden = true
        }
    }

    private func show(_ line: StatusLine, in item: NSMenuItem) {
        item.title = line.text
        item.setSymbol(line.symbol)
    }

    /// Show the launch-at-login state as a checkmark; hidden when not
    /// running from the app bundle.
    func updateLaunchAtLogin(_ state: LaunchAtLogin.State) {
        launchAtLoginItem.isHidden = state == .unavailable
        launchAtLoginItem.state = state == .enabled ? .on : .off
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
    @objc private func muteClicked() { onToggleMute?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func launchAtLoginClicked() { onToggleLaunchAtLogin?() }
    @objc private func quitClicked() { onQuit?() }
}

extension NSMenuItem {
    /// Show a system SF Symbol, drawn by macOS at menu-text size and tinted
    /// with the theme (used through the API only, never exported as artwork).
    /// nil leaves a blank of the same size, so the text still lines up with
    /// items that have a symbol.
    func setSymbol(_ name: String?) {
        image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } ?? Self.blank
    }

    private static let blank = NSImage(size: NSSize(width: 16, height: 16))
}
