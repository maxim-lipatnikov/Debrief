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
            let item = NSMenuItem(title: title(session), action: nil, keyEquivalent: "")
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
            menu.addItem(all)
        }
        return menu
    }

    /// "✓ Dec 3, 09:59 · Weekly Sync", "⚠ Dec 2, 16:00 · Recap failed: Timed out":
    /// the same symbols and words as the status line at the top of the menu.
    static func title(_ session: SessionInfo) -> String {
        let state = session.state
        let when = date(session.id)
        let step = state?.step.flatMap(Step.init(rawValue:))
        switch session.status {
        case .done:
            let name = state?.fields?["title"] ?? state?.fields?.values.filter { !$0.isEmpty }.sorted().first
            return "✓ \(when) · \(name ?? "Processed")"
        case .processing:
            let doing = step.map(StatusText.doing) ?? "∿ Processing"
            let symbol = doing.prefix(1), verb = doing.dropFirst(2)
            return "\(symbol) \(when) · \(verb)"
        case .failed:
            let reason = state?.error.map { ": " + ProcessingQueue.reason($0) } ?? ""
            return "⚠ \(when) · \(StatusText.failed(step))\(reason)"
        case .new:
            return "○ \(when) · Not processed"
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
        func add(_ title: String, _ action: Selector, _ value: Any, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = value
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let state = session.state
        // Always listed, greyed out when the file is not there, so every
        // recording's menu looks the same.
        let files = [
            ("Open Transcript", state?.transcript_path), ("Open Enhanced Transcript", state?.enhanced_path),
            ("Open Recap", state?.recap_path),
        ]
        for (title, path) in files {
            let exists = path.map { FileManager.default.fileExists(atPath: $0) } ?? false
            add(title, #selector(SettingsMenu.openFile), URL(fileURLWithPath: path ?? "/"), enabled: exists)
        }
        menu.addItem(.separator())

        // Nothing is queued twice: while a recording is processed its actions wait.
        let idle = session.status != .processing
        let transcribed = FileManager.default.fileExists(atPath: Processor.transcriptJSON(session.dir).path)
        let one = [session.dir]
        if session.status == .failed || session.status == .new {
            add("Finish Processing", #selector(SettingsMenu.processRecording), Job(one, .auto), enabled: idle)
        }
        // One item per enabled step: redo from that step on.
        for (step, title) in redoItems(enhance: enhance, recap: recap) {
            add(title, #selector(SettingsMenu.processRecording),
                Job(one, step == .transcribe ? .force : .from(step)),
                enabled: idle && (step == .transcribe || transcribed))
        }
        menu.addItem(.separator())
        add("Open Recording Folder", #selector(SettingsMenu.openFolder), session.dir)
        menu.addItem(.separator())
        add("Delete Recording…", #selector(SettingsMenu.deleteRecording), session.dir, enabled: idle)
        return menu
    }
}
