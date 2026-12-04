import AppKit

/// A Debrief window for editing a longer text (a prompt, the context), in
/// the same style as Edit File Name: the text, a hint, and buttons.
@MainActor
enum TextEditorAlert {
    enum Result {
        case save(String)
        case cancel
        /// The optional third button, e.g. "Reset to Default".
        case extra
    }

    static func run(title: String, hint: String, text: String, extraButton: String? = nil) -> Result {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 620, height: 420))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: scroll.bounds)
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 4, height: 6)
        // Plain Markdown: no curly quotes, dashes or replaced "->".
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.string = text
        scroll.documentView = textView

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = hint
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if let extraButton { alert.addButton(withTitle: extraButton) }
        alert.window.initialFirstResponder = textView
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save(textView.string)
        case .alertThirdButtonReturn: return .extra
        default: return .cancel
        }
    }
}

/// A Debrief window for one line of text (a name, a number, a template):
/// a hint, the field, and Save / Cancel / Reset to Default.
@MainActor
enum TextFieldAlert {
    enum Result {
        case save(String)
        case cancel
        case reset
    }

    /// `valid`: Save is enabled only while the text passes it.
    static func run(
        title: String, hint: String, value: String, placeholder: String, valid: ((String) -> Bool)? = nil
    ) -> Result {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = hint
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        field.placeholderString = placeholder
        alert.accessoryView = field
        let save = alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset to Default")
        alert.window.initialFirstResponder = field
        let validator = valid.map { Validator(save: save, valid: $0) }
        field.delegate = validator
        validator?.check(field)
        // The field holds its delegate weakly; keep it while the alert is up.
        defer { withExtendedLifetime(validator) {} }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save(field.stringValue.trimmingCharacters(in: .whitespaces))
        case .alertThirdButtonReturn: return .reset
        default: return .cancel
        }
    }
}

/// Keeps Save enabled only while the field's text is valid.
@MainActor
private final class Validator: NSObject, NSTextFieldDelegate {
    let save: NSButton
    let valid: (String) -> Bool
    init(save: NSButton, valid: @escaping (String) -> Bool) {
        self.save = save
        self.valid = valid
    }

    func check(_ field: NSTextField) { save.isEnabled = valid(field.stringValue) }

    func controlTextDidChange(_ note: Notification) {
        (note.object as? NSTextField).map(check)
    }
}

/// The File Name window: the template, what each model-filled field means,
/// and a live example that says which step fills the fields.
@MainActor
final class FileNameAlert: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    enum Result {
        case save(template: String, notes: [String: String])
        case cancel
        case reset
    }

    /// `modelOn`: whether Enhance or Recap runs, so the fields get filled.
    static func run(template: String, notes: [String: String], modelOn: Bool) -> Result {
        let window = FileNameAlert(template: template, notes: notes, modelOn: modelOn)
        return window.runModal()
    }

    private let field: NSTextField
    private let notesView: NSTextView
    private let example = NSTextField(wrappingLabelWithString: "")
    private let modelOn: Bool

    private init(template: String, notes: [String: String], modelOn: Bool) {
        self.modelOn = modelOn
        field = NSTextField(string: template)
        field.placeholderString = FileName.defaultTemplate
        notesView = NSTextView()
        super.init()
        notesView.string = FileName(template).notesText(notes)
        field.delegate = self
        notesView.delegate = self
    }

    private func runModal() -> Result {
        let width: CGFloat = 460
        func label(_ text: String) -> NSTextField {
            let l = NSTextField(wrappingLabelWithString: text)
            l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            l.textColor = .secondaryLabelColor
            return l
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        notesView.isRichText = false
        notesView.allowsUndo = true
        notesView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        notesView.textContainerInset = NSSize(width: 4, height: 6)
        notesView.isAutomaticQuoteSubstitutionEnabled = false
        notesView.isAutomaticDashSubstitutionEnabled = false
        notesView.isAutomaticTextReplacementEnabled = false
        notesView.isAutomaticSpellingCorrectionEnabled = false
        notesView.autoresizingMask = [.width]
        notesView.frame = NSRect(x: 0, y: 0, width: width, height: 90)
        scroll.documentView = notesView
        example.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        example.preferredMaxLayoutWidth = width

        let stack = NSStackView(views: [
            field,
            label("Field descriptions, one per line, name: what it means"),
            scroll,
            example,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(12, after: field)
        stack.setCustomSpacing(12, after: scroll)
        for view in [field, scroll, example] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        scroll.heightAnchor.constraint(equalToConstant: 90).isActive = true
        refresh()
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)

        let alert = NSAlert()
        alert.messageText = "File Name"
        alert.informativeText = """
            Names transcripts, enhanced transcripts and recaps.

            • {date} and {time} always work.
            • Other fields, like {title}, are filled by the model when Enhance or Recap is on, \
            in its usual request.
            • A field is filled only if it is described below.
            """
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset to Default")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let template = field.stringValue.trimmingCharacters(in: .whitespaces)
            return .save(template: template, notes: FileName.parseNotes(notesView.string))
        case .alertThirdButtonReturn: return .reset
        default: return .cancel
        }
    }

    /// "Example: 2026-12-04 11-01 ‹title›.md" with the described fields,
    /// and a warning when no model step runs.
    private func refresh() {
        let name = FileName(field.stringValue)
        let notes = FileName.parseNotes(notesView.string)
        let filled = modelOn ? name.fields(described: notes) : []
        let values = Dictionary(uniqueKeysWithValues: filled.map { ($0, "‹\($0)›") })
        var text = "Example: \(name.render(start: Date(), values: values)).md"
        if !modelOn, !name.fields.isEmpty {
            text += "\nEnhance and Recap are off, so only {date} and {time} are used now."
        }
        example.stringValue = text
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }
    func textDidChange(_ notification: Notification) { refresh() }
}
