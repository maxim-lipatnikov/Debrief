import AppKit

/// "Manage Models…": add an API with its key, or choose which models a
/// provider offers in the Model menu. The same settings as
/// `debrief config provider`; keys go to the Keychain.
@MainActor
enum ManageModels {
    static func run() {
        let form = ProviderForm()
        let alert = NSAlert()
        alert.messageText = "Manage Models"
        alert.informativeText = """
            Claude Code and Codex are found on this Mac. Add an API with its key to use \
            its models; the key is kept in the Keychain. With an API, transcript text goes \
            to that service; audio never leaves your Mac.
            """
        alert.accessoryView = form.view
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove")
        form.removeButton = alert.buttons[2]
        form.update()
        alert.window.initialFirstResponder = form.models
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: report { try form.save() }
        case .alertThirdButtonReturn: report { try form.remove() }
        default: break
        }
    }

    private static func report(_ body: () throws -> Void) {
        do { try body() } catch {
            let alert = NSAlert()
            alert.messageText = "Could not save"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }
}

@MainActor
private final class ProviderForm: NSObject {
    enum Choice {
        case existing(Provider)
        case preset(String)
        case custom
    }

    let picker = NSPopUpButton()
    let name = NSTextField()
    let kind = NSPopUpButton()
    let baseURL = NSTextField()
    let key = NSSecureTextField()
    let models = NSTextField()
    let hint = NSTextField(wrappingLabelWithString: "")
    var removeButton: NSButton?
    private(set) var choices: [Choice] = []
    let view: NSView

    override init() {
        let grid = NSGridView(views: [
            [Self.label("Provider"), picker],
            [Self.label("Name"), name],
            [Self.label("Protocol"), kind],
            [Self.label("Address"), baseURL],
            [Self.label("API key"), key],
            [Self.label("Models"), models],
            [NSGridCell.emptyContentView, hint],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for field in [name, baseURL, key, models, hint] {
            field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        }
        grid.frame = NSRect(x: 0, y: 0, width: 380, height: grid.fittingSize.height)
        view = grid
        super.init()

        kind.addItems(withTitles: ["OpenAI-compatible", "Anthropic"])
        name.placeholderString = "e.g. work"
        baseURL.placeholderString = "https://…/v1"
        models.placeholderString = "Model names, separated by commas"
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor

        let file = Config.file
        let existing = Provider.all(file: file)
        for p in existing {
            choices.append(.existing(p))
            picker.addItem(withTitle: p.title)
        }
        picker.menu?.addItem(.separator())
        for id in Provider.presets.keys.sorted() where !existing.contains(where: { $0.id == id }) {
            choices.append(.preset(id))
            picker.addItem(withTitle: "Add \(Provider.presets[id]!.title)")
        }
        choices.append(.custom)
        picker.addItem(withTitle: "Add Another API…")
        picker.target = self
        picker.action = #selector(changed)
    }

    private static func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    /// The popup's separator is a menu item too; map the index past it.
    private var choice: Choice {
        let index = picker.indexOfSelectedItem
        let separators = picker.itemArray.prefix(index).filter(\.isSeparatorItem).count
        return choices[index - separators]
    }

    @objc func changed() { update() }

    func update() {
        name.isEnabled = false
        kind.isEnabled = false
        baseURL.isEnabled = true
        key.isEnabled = true
        key.stringValue = ""
        removeButton?.isEnabled = false
        switch choice {
        case .existing(let p) where p.isCLI:
            name.stringValue = p.id
            baseURL.stringValue = ""
            baseURL.isEnabled = false
            key.isEnabled = false
            key.placeholderString = "Uses your subscription"
            let builtIn = Provider.builtIn.first { $0.id == p.id }?.models ?? []
            models.stringValue = p.models.filter { !builtIn.contains($0) }.joined(separator: ", ")
            hint.stringValue = builtIn.isEmpty
                ? "Codex uses its default model; add others by name, e.g. gpt-5."
                : "Built in: \(builtIn.joined(separator: ", ")). Add other model names here."
            removeButton?.isEnabled = false
        case .existing(let p):
            name.stringValue = p.id
            kind.selectItem(at: p.kind == .anthropic ? 1 : 0)
            baseURL.stringValue = p.baseURL ?? ""
            key.isEnabled = p.needsKey
            key.placeholderString = Keychain.hasAPIKey(for: p.id) ? "Saved; leave empty to keep" : "Paste the key"
            if !p.needsKey { key.placeholderString = "Not needed" }
            models.stringValue = p.models.joined(separator: ", ")
            hint.stringValue = "Model names as the provider writes them, e.g. deepseek/deepseek-chat."
            removeButton?.isEnabled = true
        case .preset(let id):
            let preset = Provider.presets[id]!
            name.stringValue = id
            kind.selectItem(at: preset.kind == .anthropic ? 1 : 0)
            baseURL.stringValue = preset.baseURL
            key.isEnabled = preset.needsKey
            key.placeholderString = preset.needsKey ? "Paste the key" : "Not needed"
            models.stringValue = preset.models.joined(separator: ", ")
            hint.stringValue = "Model names as \(preset.title) writes them."
        case .custom:
            name.isEnabled = true
            kind.isEnabled = true
            name.stringValue = ""
            baseURL.stringValue = ""
            key.placeholderString = "Paste the key, or leave empty if none is needed"
            models.stringValue = ""
            hint.stringValue = "Any API that speaks the OpenAI or Anthropic protocol."
        }
    }

    private var modelList: [String] {
        models.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func save() throws {
        let file = Config.file
        let keyText = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch choice {
        case .existing(let p) where p.isCLI:
            try file.setRaw("providers.\(p.id)", modelList.isEmpty ? nil : ["models": modelList])
            return
        case .existing(var p):
            p.baseURL = baseURL.stringValue.trimmingCharacters(in: .whitespaces)
            p.models = modelList
            try file.setRaw("providers.\(p.id)", p.entry)
            if !keyText.isEmpty { try Keychain.setAPIKey(keyText, for: p.id) }
        case .preset(let id):
            let preset = Provider.presets[id]!
            if preset.needsKey, keyText.isEmpty { throw LLMError.failed("\(preset.title) needs an API key") }
            let p = Provider(
                id: id, kind: preset.kind, baseURL: baseURL.stringValue.trimmingCharacters(in: .whitespaces),
                models: modelList, needsKey: preset.needsKey)
            try file.setRaw("providers.\(id)", p.entry)
            if !keyText.isEmpty { try Keychain.setAPIKey(keyText, for: id) }
        case .custom:
            let id = name.stringValue.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
            guard !id.isEmpty, Provider.named(id, file: file) == nil else {
                throw LLMError.failed("give the API a new short name, e.g. work")
            }
            let url = baseURL.stringValue.trimmingCharacters(in: .whitespaces)
            guard URL(string: url)?.host != nil else { throw LLMError.failed("the address should look like https://…/v1") }
            let p = Provider(
                id: id, kind: kind.indexOfSelectedItem == 1 ? .anthropic : .openai, baseURL: url,
                models: modelList, needsKey: !keyText.isEmpty)
            try file.setRaw("providers.\(id)", p.entry)
            if !keyText.isEmpty { try Keychain.setAPIKey(keyText, for: id) }
        }
    }

    func remove() throws {
        guard case .existing(let p) = choice, !p.isCLI else { return }
        try Config.file.setRaw("providers.\(p.id)", nil)
        Keychain.removeAPIKey(for: p.id)
    }
}
