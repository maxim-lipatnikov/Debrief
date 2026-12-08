import AppKit

/// The Recent Recordings submenu: the last recordings with their status,
/// each with its files and the ways to process it again.
@MainActor
enum RecentRecordings {
    /// What a menu item queues: recordings and the plan to run them with.
    final class Job: NSObject {
        let dirs: [URL]
        let plan: Plan
        init(_ dirs: [URL], _ plan: Plan) {
            self.dirs = dirs
            self.plan = plan
        }
    }

    static let limit = 10

    static func menu(root: URL, target: SettingsMenu) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sessions = SessionStore.list(root: root)
        if sessions.isEmpty {
            let empty = NSMenuItem(title: "No recordings yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }
        let file = Config.file
        let enhance = file.bool("enhance.enabled") ?? false
        let recap = file.bool("recap.enabled") ?? false
        for session in sessions.prefix(limit) {
            let line = title(session)
            let item = NSMenuItem(title: line.text, action: nil, keyEquivalent: "")
            item.setSymbol(line.symbol)
            item.submenu = actions(session, enhance: enhance, recap: recap, target: target)
            menu.addItem(item)
        }
        let pending = sessions.filter { $0.status == .new || $0.status == .failed }
        if !pending.isEmpty {
            menu.addItem(.separator())
            let all = NSMenuItem(
                title: "Process All Pending (\(pending.count))", action: #selector(SettingsMenu.processRecording),
                keyEquivalent: "")
            all.target = target
            all.representedObject = Job(pending.reversed().map(\.dir), .auto)
            all.setSymbol("forward.end")
            menu.addItem(all)
        }
        return menu
    }

    /// `checkmark.circle` + "Dec 3, 09:59 · Weekly Sync",
    /// `exclamationmark.triangle` + "Dec 2, 16:00 · Recap failed: Timed out":
    /// the same words as the status line at the top of the menu.
    static func title(_ session: SessionInfo) -> StatusLine {
        let state = session.state
        let when = date(session.id)
        let step = state?.step.flatMap(Step.init(rawValue:))
        switch session.status {
        case .done:
            let name = state?.fields?["title"] ?? state?.fields?.values.filter { !$0.isEmpty }.sorted().first
            return StatusLine(symbol: StatusText.doneSymbol, text: "\(when) · \(name ?? "Processed")")
        case .processing:
            return StatusLine(symbol: "clock", text: "\(when) · \(step.map(StatusText.doing) ?? "Processing")")
        case .failed:
            let reason = state?.error.map { ": " + ProcessingQueue.reason($0) } ?? ""
            return StatusLine(symbol: StatusText.failedSymbol, text: "\(when) · \(StatusText.failed(step))\(reason)")
        case .new:
            return StatusLine(symbol: "tray", text: "\(when) · Not processed")
        }
    }

    /// "2026.12.03-0959" → "Dec 3, 09:59".
    static func date(_ id: String) -> String { StatusText.date(id) }

    /// "Redo Transcript + Enhance + Recap", "Redo Enhance + Recap", "Redo Recap":
    /// each enabled step and the enabled steps after it.
    static func redoItems(enhance: Bool, recap: Bool) -> [(Step, String)] {
        let names: [(Step, String)] =
            [(.transcribe, "Transcript")] + (enhance ? [(.enhance, "Enhance")] : []) + (recap ? [(.recap, "Recap")] : [])
        return names.indices.map { i in
            (names[i].0, "Redo " + names[i...].map(\.1).joined(separator: " + "))
        }
    }

    private static func actions(_ session: SessionInfo, enhance: Bool, recap: Bool, target: SettingsMenu) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector, _ value: Any, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.setSymbol(symbol)
            item.target = target
            item.representedObject = value
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let state = session.state
        // Always listed, greyed out when the file is not there, so every
        // recording's menu looks the same.
        let files = [
            ("Open Transcript", "doc.text", state?.transcript_path),
            ("Open Enhanced Transcript", "doc.text.fill", state?.enhanced_path),
            ("Open Recap", "list.bullet.clipboard", state?.recap_path),
        ]
        for (title, symbol, path) in files {
            let exists = path.map { FileManager.default.fileExists(atPath: $0) } ?? false
            add(title, symbol, #selector(SettingsMenu.openFile), URL(fileURLWithPath: path ?? "/"), enabled: exists)
        }
        menu.addItem(.separator())

        // Nothing is queued twice: while a recording is processed its actions wait.
        let idle = session.status != .processing
        let transcribed = FileManager.default.fileExists(atPath: Processor.transcriptJSON(session.dir).path)
        let one = [session.dir]
        if session.status == .failed || session.status == .new {
            add("Finish Processing", "forward.end", #selector(SettingsMenu.processRecording), Job(one, .auto), enabled: idle)
        }
        // One item per enabled step: redo from that step on.
        for (step, title) in redoItems(enhance: enhance, recap: recap) {
            add(title, "arrow.clockwise", #selector(SettingsMenu.processRecording),
                Job(one, step == .transcribe ? .force : .from(step)),
                enabled: idle && (step == .transcribe || transcribed))
        }
        menu.addItem(.separator())
        add("Open Recording Folder", "folder", #selector(SettingsMenu.openFolder), session.dir)
        menu.addItem(.separator())
        add("Delete…", "trash", #selector(SettingsMenu.deleteRecording), session.dir, enabled: idle)
        return menu
    }
}
