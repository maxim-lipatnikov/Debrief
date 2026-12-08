import AppKit

/// The settings part of the menu bar menu. Each pipeline step is a main-menu
/// item (checked while the step is on) with a submenu: a one-line description,
/// "Turn On/Off …", and the step's settings, greyed out while it is off.
/// Everything is
/// read from and written to the config file, so the menu and `debrief config`
/// always agree; `refresh` runs each time the menu opens.
@MainActor
final class SettingsMenu: NSObject {

    private struct Section {
        let key: String
        /// "Enhancing": the toggle reads "Turn On Enhancing".
        let noun: String
        /// The main-menu item that opens the submenu.
        let parent: NSMenuItem
        let toggle: NSMenuItem
        /// Greyed out while the step is off.
        let settings: [NSMenuItem]
        let model: NSMenuItem?
        let changeFolder: NSMenuItem
        let openFolder: NSMenuItem
    }

    // Recording section, around Start Recording.
    let recent = NSMenuItem(title: "Recent Recordings", action: nil, keyEquivalent: "")
    let changeRecordings = NSMenuItem(title: "Change Recordings Folder…", action: nil, keyEquivalent: "")
    let echo = NSMenuItem(title: "Echo Cancellation", action: nil, keyEquivalent: "")
    /// Transcribe, Enhance, Recap: one main-menu item each.
    var stepItems: [NSMenuItem] { sections.map(\.parent) }
    /// File name and context: shared by both model steps.
    let generalItems: [NSMenuItem]
    private let sections: [Section]
    private let speakerName: NSMenuItem
    private let separation: NSMenuItem

    /// Set by the app: where recordings are, whether one is running, and how
    /// to queue a recording for processing or restart the app.
    var recordingsRoot: () -> URL = { Config.resolveRoot(cliOverride: nil) }
    var isRecording: () -> Bool = { false }
    var onProcess: ((URL, Plan) -> Void)?
    var onRelaunch: (() -> Void)?

    override init() {
        func item(_ title: String, _ key: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = key
            return item
        }
        speakerName = item("Your Speaker Name", "transcript")
        separation = item("Speaker Separation…", "transcript")
        speakerName.setSymbol("person")
        separation.setSymbol("person.2")
        func model(_ key: String) -> [NSMenuItem] {
            let model = item("Model", key), prompt = item("Edit Prompt…", key)
            model.setSymbol("cpu")
            prompt.setSymbol("square.and.pencil")
            return [model, prompt]
        }
        let steps: [(key: String, title: String, symbol: String, about: String, noun: String, settings: [NSMenuItem])] = [
            ("transcript", "Transcribe", "text.quote", "Turns each recording into text", "Transcribing", [speakerName, separation]),
            ("enhance", "Enhance", "wand.and.stars", "Cleans up transcripts with AI", "Enhancing", model("enhance")),
            ("recap", "Recap", "list.bullet.rectangle", "Summary, decisions, action items", "Recaps", model("recap")),
        ]
        sections = steps.map { step in
            let section = Section(
                key: step.key, noun: step.noun, parent: item(step.title, step.key), toggle: item("", step.key),
                settings: step.settings, model: step.key == "transcript" ? nil : step.settings[0],
                changeFolder: item("Change Folder…", step.key), openFolder: item("Open Folder", step.key))
            // The step's own symbol on its parent and on the description
            // line, so the submenu reads as a continuation of the item.
            section.parent.setSymbol(step.symbol)
            section.toggle.setSymbol("power")
            section.openFolder.setSymbol("folder")
            section.changeFolder.setSymbol("folder.badge.gearshape")
            let about = NSMenuItem(title: step.about, action: nil, keyEquivalent: "")
            about.isEnabled = false
            about.setSymbol(step.symbol)
            let menu = NSMenu()
            menu.autoenablesItems = false
            for entry in [[about], [section.toggle], section.settings, [section.openFolder, section.changeFolder]] {
                if menu.numberOfItems > 0 { menu.addItem(.separator()) }
                entry.forEach(menu.addItem)
            }
            section.parent.submenu = menu
            return section
        }
        generalItems = [
            NSMenuItem(title: "Edit File Name…", action: nil, keyEquivalent: ""),
            NSMenuItem(title: "Edit Context…", action: nil, keyEquivalent: ""),
        ]
        super.init()
        recent.submenu = NSMenu()
        echo.toolTip = "Turn on for calls on laptop speakers: removes the other side from your microphone track. Applies from the next recording."
        speakerName.toolTip = "How your own lines (the microphone track) are labeled in transcripts."
        separation.toolTip = "How readily different voices are told apart."
        var actions: [(NSMenuItem, Selector)] = [
            (changeRecordings, #selector(chooseRecordingsFolder)), (echo, #selector(toggleEcho)),
            (speakerName, #selector(editSpeakerName)), (separation, #selector(editSeparation)),
            (generalItems[0], #selector(editFileName)), (generalItems[1], #selector(editContext)),
        ]
        for s in sections {
            actions += [
                (s.toggle, #selector(toggleStep)), (s.changeFolder, #selector(chooseFolder)),
                (s.openFolder, #selector(openFolder)),
            ]
            if s.key != "transcript" { actions.append((s.settings[1], #selector(editPrompt))) }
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
        echo.state = Config.micVoiceProcessing() ? .on : .off
        changeRecordings.isEnabled = !isRecording()
        changeRecordings.toolTip = Self.tilde(recordingsRoot())
        speakerName.title = "Your Speaker Name: \(Config.name())…"
        separation.title = "Speaker Separation: \(Config.transcription().diarizationThreshold)…"
        let transcribing = Self.isOn("transcript", file: file)
        for s in sections {
            let enabled = Self.isOn(s.key, file: file)
            s.parent.state = enabled ? .on : .off
            // Enhance and Recap work on the transcript: without it they never run.
            if s.key != "transcript" {
                s.parent.isEnabled = transcribing
                s.parent.toolTip = transcribing ? nil : "Turn on Transcribe first."
            }
            s.toggle.title = (enabled ? "Turn Off " : "Turn On ") + s.noun
            // Old files stay reachable: the folder items work while it is off.
            for item in s.settings { item.isEnabled = enabled }
            if let model = s.model {
                model.title = "Model: " + Self.modelLabel(s.key, file: file)
                model.submenu = modelMenu(s.key, file: file, enabled: enabled)
            }
            let dir = Self.dir(s.key, file: file)
            s.changeFolder.toolTip = Self.tilde(dir)
            s.openFolder.representedObject = dir
            s.openFolder.toolTip = Self.tilde(dir)
        }
        recent.submenu = RecentRecordings.menu(root: recordingsRoot(), target: self)
    }

    private static func currentModel(_ key: String, file: ConfigFile) -> String {
        file.string("\(key).model") ?? Config.setting("\(key).model")?.defaultValue ?? ""
    }

    /// "Opus, medium" for the menu.
    private static func modelLabel(_ key: String, file: ConfigFile) -> String {
        let spec = try? ModelSpec(parsing: currentModel(key, file: file))
        let name = spec.map { title($0, file: file) } ?? currentModel(key, file: file)
        return file.string("\(key).effort").map { "\(name), \(effortTitle($0))" } ?? name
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

    private static func isOn(_ key: String, file: ConfigFile) -> Bool {
        file.bool("\(key).enabled") ?? (Config.setting("\(key).enabled")?.defaultValue == "true")
    }

    @objc private func toggleStep(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        set("\(key).enabled", Self.isOn(key, file: Config.file) ? "false" : "true")
    }

    @objc private func toggleEcho(_ sender: NSMenuItem) {
        set("mic_voice_processing", sender.state == .on ? "false" : "true")
    }

    @objc private func editSpeakerName() {
        let result = TextFieldAlert.run(
            title: "Your Speaker Name",
            hint: "How your own lines (the microphone track) are labeled in transcripts, e.g. \"Alex: Let's start\". "
                + "The other side of the call is told apart by voice.",
            value: Config.name(), placeholder: "Me")
        switch result {
        case .save(let value) where !value.isEmpty: set("name", value)
        case .save, .reset: perform { try Config.file.unset("name") }
        case .cancel: break
        }
    }

    @objc private func editSeparation() {
        let current = Config.transcription().diarizationThreshold
        let result = TextFieldAlert.run(
            title: "Speaker Separation",
            hint: """
                A number between 0 and 1; the default is 0.6.
                Raise it (e.g. 0.7) if one person is split into several speakers.
                Lower it (e.g. 0.5) if different people are merged into one.
                Applies to new transcripts; use Recent Recordings ▸ Redo Transcript for old ones.
                """,
            value: String(current), placeholder: "0.6", valid: { Self.separation($0) != nil })
        switch result {
        case .save(let raw):
            guard let v = Self.separation(raw) else { return }
            set("transcript.diarization_threshold", String(v))
        case .reset: perform { try Config.file.unset("transcript.diarization_threshold") }
        case .cancel: break
        }
    }

    /// "0.7" or "0,7" → 0.7; nil unless strictly between 0 and 1.
    static func separation(_ raw: String) -> Double? {
        guard let v = Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
            v > 0, v < 1
        else { return nil }
        return v
    }

    /// The app reads the recordings folder once at launch, so it restarts.
    @objc private func chooseRecordingsFolder() {
        guard !isRecording() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = recordingsRoot()
        panel.prompt = "Choose"
        panel.message = "Folder for recordings (audio). Debrief restarts to use it."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, url.standardizedFileURL != recordingsRoot().standardizedFileURL
        else { return }
        set("recordings_dir", (url.path as NSString).abbreviatingWithTildeInPath)
        onRelaunch?()
    }

    @objc func processRecording(_ sender: NSMenuItem) {
        guard let job = sender.representedObject as? RecentRecordings.Job else { return }
        for dir in job.dirs { onProcess?(dir, job.plan) }
    }

    @objc func deleteRecording(_ sender: NSMenuItem) {
        guard let dir = sender.representedObject as? URL else { return }
        DeleteRecordingAlert.run(SessionInfo(id: dir.lastPathComponent, dir: dir, state: SessionStore.readState(dir)))
        refresh()
    }

    @objc func openFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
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
        panel.message = ["transcript": "Folder for transcripts", "enhance": "Folder for enhanced transcripts"][key]
            ?? "Folder for recaps"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set("\(key).dir", (url.path as NSString).abbreviatingWithTildeInPath)
    }

    @objc func openFolder(_ sender: NSMenuItem) {
        guard let dir = sender.representedObject as? URL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func editFileName() {
        let file = Config.file
        // Enhance or Recap fills the fields; neither runs without a transcript.
        let modelOn = Self.isOn("transcript", file: file)
            && (Self.isOn("enhance", file: file) || Self.isOn("recap", file: file))
        let result = FileNameAlert.run(template: Config.fileName().template, notes: Config.fieldNotes(), modelOn: modelOn)
        switch result {
        case .save(let template, let notes):
            perform {
                if template.isEmpty || template == FileName.defaultTemplate {
                    try file.unset("file_name")
                } else {
                    try file.set("file_name", to: template)
                }
                try file.setRaw("file_fields", notes == FileName.defaultNotes ? nil : notes)
            }
        case .reset:
            perform {
                try file.unset("file_name")
                try file.setRaw("file_fields", nil)
            }
        case .cancel: break
        }
    }

    @objc private func editContext() {
        perform {
            let url = try ContextFile.ensureFile()
            let text = try String(contentsOf: url, encoding: .utf8)
            let result = TextEditorAlert.run(
                title: "Context",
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
        }
        refresh()
    }

}

/// The context file, created from a short template when it does not exist.
enum ContextFile {
    static let template = """
        # Context

        <!-- What the language model should know: who is who and what words mean.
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
        switch Config.contextFile() {
        case .file(let existing): return existing
        case .missing(let configured): url = configured
        case .none: url = Config.expandFile(Config.defaultContext)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(template.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }
}
