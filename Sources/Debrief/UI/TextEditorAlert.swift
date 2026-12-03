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
