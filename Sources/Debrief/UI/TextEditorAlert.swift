import AppKit

/// A Debrief window for editing a longer text (a prompt, the glossary), in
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

    static func run(title: String, hint: String, value: String, placeholder: String) -> Result {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = hint
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = value
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset to Default")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save(field.stringValue.trimmingCharacters(in: .whitespaces))
        case .alertThirdButtonReturn: return .reset
        default: return .cancel
        }
    }
}
