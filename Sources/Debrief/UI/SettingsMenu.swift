import AppKit

/// The settings part of the menu bar menu, laid out flat: each model step
/// is a section whose header turns it on and off, with its settings
/// indented right under it (greyed out while the step is off). Everything is
/// read from and written to the config file, so the menu and `debrief config`
/// always agree; `refresh` runs each time the menu opens.
@MainActor
final class SettingsMenu: NSObject {
    static let models = ["claude-cli:opus", "claude-cli:sonnet", "claude-cli:haiku"]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]

    private struct Section {
        let key: String
        let header: NSMenuItem
        let prompt: NSMenuItem
        let model: NSMenuItem
        let changeFolder: NSMenuItem
        let openFolder: NSMenuItem
        var items: [NSMenuItem] { [header, prompt, model, changeFolder, openFolder] }
    }

    /// Goes under Start Recording.
    let openTranscripts: NSMenuItem
    /// One group per model step, each to be framed by separators.
    var stepGroups: [[NSMenuItem]] { sections.map(\.items) }
    /// File name and glossary: shared by both steps.
    let generalItems: [NSMenuItem]
    private let sections: [Section]

    override init() {
        openTranscripts = NSMenuItem(title: "Open Transcripts Folder", action: nil, keyEquivalent: "")
        sections = [("enhance", "Enhance Transcripts", "Open Enhanced Folder"), ("recap", "Write Recaps", "Open Recaps Folder")]
            .map { key, title, open in
                func item(_ title: String) -> NSMenuItem {
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.representedObject = key
                    item.indentationLevel = 1
                    return item
                }
                let header = item(title)
                header.indentationLevel = 0
                return Section(
                    key: key, header: header, prompt: item("Edit Prompt…"), model: item("Model"),
                    changeFolder: item("Change Folder…"), openFolder: item(open))
            }
        generalItems = [
            NSMenuItem(title: "Edit File Name…", action: nil, keyEquivalent: ""),
            NSMenuItem(title: "Edit Glossary…", action: nil, keyEquivalent: ""),
        ]
        super.init()
        let actions: [(NSMenuItem, Selector)] =
            [(openTranscripts, #selector(openFolder)), (generalItems[0], #selector(editFileName)),
             (generalItems[1], #selector(editGlossary))]
            + sections.flatMap { s in
                [(s.header, #selector(toggleStep)), (s.prompt, #selector(editPrompt)),
                 (s.changeFolder, #selector(chooseFolder)), (s.openFolder, #selector(openFolder))]
            }
        for (item, action) in actions {
            item.target = self
            item.action = action
        }
        refresh()
    }

    /// Re-read the config; call right before the menu opens.
    func refresh() {
        let file = Config.file
        let transcripts = Self.dir("transcript", file: file)
        openTranscripts.representedObject = transcripts
        openTranscripts.toolTip = Self.tilde(transcripts)
        for s in sections {
            let enabled = file.bool("\(s.key).enabled") ?? false
            s.header.state = enabled ? .on : .off
            for item in [s.prompt, s.model, s.changeFolder] { item.isEnabled = enabled }
            s.model.title = "Model: " + Self.modelLabel(s.key, file: file)
            s.model.submenu = modelMenu(s.key, file: file, enabled: enabled)
            let dir = Self.dir(s.key, file: file)
            s.changeFolder.toolTip = Self.tilde(dir)
            s.openFolder.representedObject = dir
            s.openFolder.toolTip = Self.tilde(dir)
        }
    }

    private static func currentModel(_ key: String, file: ConfigFile) -> String {
        file.string("\(key).model") ?? Config.setting("\(key).model")?.defaultValue ?? ""
    }

    /// "Opus, medium" for the menu.
    private static func modelLabel(_ key: String, file: ConfigFile) -> String {
        let name = title(currentModel(key, file: file))
        return file.string("\(key).effort").map { "\(name), \($0)" } ?? name
    }

    private static func title(_ model: String) -> String {
        model.hasPrefix("claude-cli:") ? String(model.dropFirst("claude-cli:".count)).capitalized : model
    }

    private static func tilde(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func modelMenu(_ key: String, file: ConfigFile, enabled: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let model = Self.currentModel(key, file: file)
        let models = Self.models.contains(model) ? Self.models : Self.models + [model]
        for m in models {
            add(menu, Self.title(m), #selector(setModel), [key, m]).state = m == model ? .on : .off
        }
        menu.addItem(.separator())
        let header = NSMenuItem(title: "Effort", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let effort = file.string("\(key).effort")
        add(menu, "Default", #selector(setEffort), [key, ""]).state = effort == nil ? .on : .off
        for e in Self.efforts {
            add(menu, e.capitalized, #selector(setEffort), [key, e]).state = e == effort ? .on : .off
        }
        return menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ value: Any) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        menu.addItem(item)
        return item
    }

    private static func dir(_ key: String, file: ConfigFile) -> URL {
        Config.expand(file.string("\(key).dir") ?? Config.setting("\(key).dir")?.defaultValue ?? "~")
    }

    // MARK: - Actions

    @objc private func toggleStep(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        set("\(key).enabled", sender.state == .on ? "false" : "true")
    }

    @objc private func setModel(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String] else { return }
        set("\(v[0]).model", v[1])
    }

    @objc private func setEffort(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String] else { return }
        if v[1].isEmpty {
            perform { try Config.file.unset("\(v[0]).effort") }
        } else {
            set("\(v[0]).effort", v[1])
        }
    }

    @objc private func editPrompt(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        perform { Self.openInTextEditor(try Prompts.userCopy(name)) }
    }

    @objc private func chooseFolder(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = Self.dir(key, file: Config.file)
        panel.prompt = "Choose"
        panel.message = key == "enhance" ? "Folder for enhanced transcripts" : "Folder for recaps"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set("\(key).dir", (url.path as NSString).abbreviatingWithTildeInPath)
    }

    @objc private func openFolder(_ sender: NSMenuItem) {
        guard let dir = sender.representedObject as? URL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func editFileName() {
        let alert = NSAlert()
        alert.messageText = "File Name"
        alert.informativeText = """
            Name of enhanced transcripts and recaps. {date} and {time} come from the recording; \
            any other {field}, such as {title} or {participants}, is filled by the model.

            Example: {date} {time} {title} → 2026-12-03 09-59 Release planning

            Raw transcripts are always named {date} {time}.
            """
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = Config.fileName().template
        field.placeholderString = FileName.defaultTemplate
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset to Default")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let value = field.stringValue.trimmingCharacters(in: .whitespaces)
            if value.isEmpty || value == FileName.defaultTemplate {
                perform { try Config.file.unset("file_name") }
            } else {
                set("file_name", value)
            }
        case .alertThirdButtonReturn:
            perform { try Config.file.unset("file_name") }
        default:
            break
        }
    }

    @objc private func editGlossary() {
        perform { Self.openInTextEditor(try Glossary.ensureFile()) }
    }

    private func set(_ key: String, _ value: String) {
        perform { try Config.file.set(key, to: value) }
    }

    private func perform(_ body: () throws -> Void) {
        do { try body() } catch {
            Log.error("settings: \(error)")
            notifyUser(title: "Debrief: could not change settings", body: "\(error)")
        }
        refresh()
    }

    /// The default text editor, as `open -t` does: Markdown files would
    /// otherwise open in whatever app claims `.md` (often not an editor).
    static func openInTextEditor(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-t", url.path]
        try? process.run()
    }
}

/// The glossary file, created from a short template when it does not exist.
enum Glossary {
    static let template = """
        # Glossary

        <!-- Context for the language model: who is who and what words mean.
        Write it the way you would brief a new colleague. Examples:

        ## People
        - Sam Lee: product manager
        - Priya: data engineer

        ## Terms
        - Atlas: our internal reporting tool
        - "get hub" -> GitHub
        -->

        """

    /// What the model reads: the file without HTML comments, so the
    /// template's examples never reach it; nil when nothing is left.
    static func text(_ raw: String) -> String? {
        let stripped = raw.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
        let lines = stripped.split(separator: "\n", omittingEmptySubsequences: false)
        let meaningful = lines.contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }
        return meaningful ? stripped.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    static func ensureFile() throws -> URL {
        let url: URL
        switch Config.glossary() {
        case .file(let existing): return existing
        case .missing(let configured): url = configured
        case .none: url = Config.expandFile(Config.defaultGlossary)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(template.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }
}
