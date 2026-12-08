import Foundation

/// One status line in the menu: an SF Symbol name for the item's image and
/// the text after it, e.g. `captions.bubble` + "Transcribing 11:01 · 0:42".
struct StatusLine: Equatable {
    var symbol: String
    var text: String
}

/// The status lines at the top of the menu.
enum StatusText {
    static let failedSymbol = "exclamationmark.triangle"
    static let doneSymbol = "checkmark.circle"

    /// The processing line; nil when there is nothing to report.
    static func processing(_ status: ProcessingQueue.Status, now: Date = Date()) -> StatusLine? {
        switch status {
        case .idle:
            return nil
        case .processing(let id, let step, let since, let queued):
            let meeting = meeting(id, now: now)
            let elapsed = duration(now.timeIntervalSince(since))
            // "Writing recap" is two words, so the meeting gets its own dot.
            var line = "\(doing(step))\(step == .recap ? " ·" : "") \(meeting) · \(elapsed)"
            if queued > 0 { line += " · \(queued) more" }
            return StatusLine(symbol: symbol(step), text: line)
        case .failed(let id, let step, let reason):
            return StatusLine(symbol: failedSymbol, text: "\(failed(step)) · \(meeting(id, now: now)): \(reason)")
        case .done(let id, let took):
            return StatusLine(symbol: doneSymbol, text: "Processed · \(meeting(id, now: now)) · \(duration(took))")
        }
    }

    /// The verb of a running step: "Transcribing".
    static func doing(_ step: Step) -> String {
        switch step {
        case .transcribe: return "Transcribing"
        case .enhance: return "Enhancing"
        case .recap: return "Writing recap"
        }
    }

    /// The SF Symbol of a running step.
    static func symbol(_ step: Step) -> String {
        switch step {
        case .transcribe: return "captions.bubble"
        case .enhance: return "sparkles"
        case .recap: return "square.and.pencil"
        }
    }

    /// "Recap failed"; "Processing failed" when the step is unknown.
    static func failed(_ step: Step?) -> String {
        switch step {
        case .transcribe: return "Transcription failed"
        case .enhance: return "Enhance failed"
        case .recap: return "Recap failed"
        case nil: return "Processing failed"
        }
    }

    /// "11:01" for a recording from today, "Dec 3, 11:01" otherwise.
    static func meeting(_ id: String, now: Date = Date()) -> String {
        guard let date = parse(id) else { return id }
        return format(date, Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d, HH:mm")
    }

    /// "2026.12.03-0959" → "Dec 3, 09:59", whatever the day.
    static func date(_ id: String) -> String {
        parse(id).map { format($0, "MMM d, HH:mm") } ?? id
    }

    private static func parse(_ id: String) -> Date? {
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy.MM.dd-HHmm"
        return parse.date(from: String(id.prefix(15)))
    }

    private static func format(_ date: Date, _ format: String) -> String {
        let show = DateFormatter()
        show.locale = Locale(identifier: "en_US_POSIX")
        show.dateFormat = format
        return show.string(from: date)
    }

    /// "0:42", "12:34", "1:02:03".
    static func duration(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
