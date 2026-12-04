import AppKit

/// The Delete Recording window: one checkbox per thing a recording left
/// behind, greyed out when it does not exist. Chosen items go to the Trash.
@MainActor
final class DeleteRecordingAlert: NSObject {
    /// One thing that can be deleted; `url` is nil when it does not exist.
    struct Part: Equatable {
        let name: String
        let url: URL?
    }

    /// The recording folder (audio and working files) and the Markdown
    /// files made from it, in menu order.
    nonisolated static func parts(_ session: SessionInfo) -> [Part] {
        let state = session.state
        func existing(_ path: String?) -> URL? {
            guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        }
        return [
            Part(name: "Recording (audio and working files)", url: existing(session.dir.path)),
            Part(name: "Transcript", url: existing(state?.transcript_path)),
            Part(name: "Enhanced transcript", url: existing(state?.enhanced_path)),
            Part(name: "Recap", url: existing(state?.recap_path)),
        ]
    }

    private var boxes: [(NSButton, URL)] = []
    private var trashButton: NSButton?

    /// Asks what to delete and moves it to the Trash.
    static func run(_ session: SessionInfo) {
        let chosen = DeleteRecordingAlert().ask(session)
        guard !chosen.isEmpty else { return }
        Task {
            var failed: [String] = []
            for url in chosen where !(await trash(url)) { failed.append(url.lastPathComponent) }
            guard !failed.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = "Some items were not moved to the Trash"
            alert.informativeText = failed.joined(separator: "\n")
            alert.runModal()
        }
    }

    /// The Trash, or for iCloud files that refuse it, the way Finder does it
    /// (iCloud's Recently Deleted).
    private static func trash(_ url: URL) async -> Bool {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            do {
                _ = try await NSWorkspace.shared.recycle([url])
            } catch {
                Log.error("could not move \(url.path) to Trash: \(error)")
                return false
            }
        }
        Log.info("moved to Trash: \(url.lastPathComponent)")
        return true
    }

    private func ask(_ session: SessionInfo) -> [URL] {
        let alert = NSAlert()
        alert.messageText = "Delete from the recording of \(StatusText.date(session.id))"
        alert.informativeText = "The chosen items move to the Trash, so you can still put them back."
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for part in Self.parts(session) {
            let box = NSButton(checkboxWithTitle: part.name, target: self, action: #selector(changed))
            box.state = part.url == nil ? .off : .on
            box.isEnabled = part.url != nil
            stack.addArrangedSubview(box)
            if let url = part.url { boxes.append((box, url)) }
        }
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack
        let trash = alert.addButton(withTitle: "Move to Trash")
        trash.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        trashButton = trash
        changed()
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return [] }
        return boxes.filter { $0.0.state == .on }.map(\.1)
    }

    @objc private func changed() {
        trashButton?.isEnabled = boxes.contains { $0.0.state == .on }
    }
}
