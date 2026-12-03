import AppKit

/// The settings part of the menu bar menu, laid out flat: each model step
/// is a section whose header turns it on and off, with its settings
/// indented right under it (greyed out while the step is off). Everything is
/// read from and written to the config file, so the menu and `debrief config`
/// always agree; `refresh` runs each time the menu opens.
@MainActor
final class SettingsMenu: NSObject {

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
        sections = [("enhance", "Enhance Transcripts", "Open Enhanced Folder"), ("recap", "Recap Transcripts", "Open Recaps Folder")]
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
        let spec = try? ModelSpec(parsing: currentModel(key, file: file))
        let name = spec.map { title($0, file: file) } ?? currentModel(key, file: file)
        return file.string("\(key).effort").map { "\(name), \($0)" } ?? name
    }

    /// A model as the menu shows it: "Opus", "Codex", "deepseek-chat".
    static func title(_ spec: ModelSpec, file: ConfigFile) -> String {
        guard let model = spec.model else { return Provider.named(spec.backend, file: file)?.title ?? spec.backend }
        if spec.backend == "claude-cli" { return model.capitalized }
        return model.split(separator: "/").last.map(String.init) ?? model
    }

    private static func tilde(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    /// Models grouped by provider. Only providers that can be used now are
    /// listed, plus the one in use even when it is not ready.
    private func modelMenu(_ key: String, file: ConfigFile, enabled: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = Self.currentModel(key, file: file)
        let currentSpec = try? ModelSpec(parsing: current)
        for provider in Provider.all(file: file) {
            let ready = provider.isReady
            guard ready || provider.id == currentSpec?.backend else { continue }
            let header = NSMenuItem(
                title: ready ? provider.title : "\(provider.title) (not ready)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            var specs = provider.models.map { "\(provider.id):\($0)" }
            if provider.models.isEmpty { specs = [provider.id] }
            if currentSpec?.backend == provider.id, !specs.contains(current) { specs.append(current) }
            for spec in specs {
                let parsed = (try? ModelSpec(parsing: spec)) ?? ModelSpec(backend: provider.id, model: nil)
                let title = parsed.model == nil ? "Default model" : Self.title(parsed, file: file)
                let item = add(menu, title, #selector(setModel), [key, spec])
                item.state = spec == current ? .on : .off
                item.indentationLevel = 1
                item.toolTip = spec
            }
        }
        // Only the levels of the selected model's provider, in its own words.
        let levels = currentSpec.flatMap { Provider.named($0.backend, file: file) }?.efforts ?? []
        if !levels.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Effort", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let effort = file.string("\(key).effort")
            let def = add(menu, "Default", #selector(setEffort), [key, ""])
            def.state = effort == nil ? .on : .off
            def.indentationLevel = 1
            for e in levels {
                let item = add(menu, Self.effortTitle(e), #selector(setEffort), [key, e])
                item.state = e == effort ? .on : .off
                item.indentationLevel = 1
            }
        }
        menu.addItem(.separator())
        add(menu, "Manage Models…", #selector(manageModels), key)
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

    static func effortTitle(_ effort: String) -> String {
        effort == "xhigh" ? "Extra High" : effort.capitalized
    }

    /// A new model keeps the effort only when its provider has that level.
    @objc private func setModel(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String] else { return }
        let file = Config.file
        let levels = (try? ModelSpec(parsing: v[1])).flatMap { Provider.named($0.backend, file: file) }?.efforts ?? []
        if let effort = file.string("\(v[0]).effort"), !levels.contains(effort) {
            perform { try file.unset("\(v[0]).effort") }
        }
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

    @objc private func manageModels(_ sender: NSMenuItem) {
        ManageModels.run()
        refresh()
    }

    @objc private func editPrompt(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let hint = name == "enhance"
            ? "How the enhanced transcript is written: what to fix, how to write names, numbers and terms."
            : "What the recap contains and how it is laid out."
        let result = TextEditorAlert.run(
            title: name == "enhance" ? "Enhance Prompt" : "Recap Prompt",
            hint: hint + " Saved to " + Self.tilde(Prompts.url(name)) + ".",
            text: Prompts.load(name), extraButton: "Reset to Default")
        switch result {
        case .save(let text):
            perform {
                try FileManager.default.createDirectory(at: Prompts.dir, withIntermediateDirectories: true)
                try Data((text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)
                    .write(to: Prompts.url(name), options: .atomic)
            }
        case .extra:
            // Without a copy, the built-in default is used.
            perform { try? FileManager.default.removeItem(at: Prompts.url(name)) }
        case .cancel:
            break
        }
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
        perform {
            let url = try Glossary.ensureFile()
            let text = try String(contentsOf: url, encoding: .utf8)
            let result = TextEditorAlert.run(
                title: "Glossary",
                hint: "People, roles and terms both model steps should know. Text inside <!-- --> "
                    + "is not sent. Saved to " + Self.tilde(url) + ".",
                text: text)
            if case .save(let edited) = result {
                try Data(edited.utf8).write(to: url, options: .atomic)
            }
        }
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
