import AppKit
import Foundation
import Testing

@testable import Debrief

@Suite struct StatusTextTests {
    let now: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 4, 12, 0)
        return Calendar.current.date(from: c)!
    }()

    @Test func processingLinesNameTheStepTheMeetingAndTheTime() {
        let since = now.addingTimeInterval(-42)
        #expect(StatusText.processing(.idle, now: now) == nil)
        #expect(
            StatusText.processing(.processing(session: "2026.12.04-1101", step: .transcribe, since: since, queued: 0), now: now)
                == StatusLine(symbol: "captions.bubble", text: "Transcribing 11:01 · 0:42"))
        #expect(
            StatusText.processing(.processing(session: "2026.12.04-1101", step: .enhance, since: since, queued: 0), now: now)
                == StatusLine(symbol: "sparkles", text: "Enhancing 11:01 · 0:42"))
        #expect(
            StatusText.processing(.processing(session: "2026.12.03-0959", step: .recap, since: since, queued: 2), now: now)
                == StatusLine(symbol: "square.and.pencil", text: "Writing recap · Dec 3, 09:59 · 0:42 · 2 more"))
    }

    @Test func failureLineSaysWhichStepAndWhy() {
        #expect(
            StatusText.processing(.failed(session: "2026.12.04-1101", step: .recap, reason: "timed out"), now: now)
                == StatusLine(symbol: "exclamationmark.triangle", text: "Recap failed · 11:01: timed out"))
        #expect(
            StatusText.processing(.failed(session: "2026.12.04-1101", step: nil, reason: "x"), now: now)
                == StatusLine(symbol: "exclamationmark.triangle", text: "Processing failed · 11:01: x"))
    }

    @Test func doneLineShowsTheMeetingAndTotalTime() {
        #expect(
            StatusText.processing(.done(session: "2026.12.04-1301", took: 222), now: now)
                == StatusLine(symbol: "checkmark.circle", text: "Processed · 13:01 · 3:42"))
    }

    @Test func durationsAndShortReasons() {
        #expect(StatusText.duration(3723) == "1:02:03")
        #expect(StatusText.duration(-5) == "0:00")
        struct Long: Error, CustomStringConvertible {
            var description: String { String(repeating: "a", count: 80) + "\nsecond line" }
        }
        let reason = ProcessingQueue.reason(Long())
        #expect(reason.count == 60 && reason.hasSuffix("…"))
        #expect(ProcessingQueue.reason(Processor.ProcessError.noAudio("x")) == "X has no readable audio")
    }

    @MainActor @Test func separationAcceptsOnlyNumbersBetweenZeroAndOne() {
        #expect(SettingsMenu.separation("0,7") == 0.7)
        #expect(SettingsMenu.separation(" 0.5 ") == 0.5)
        #expect(SettingsMenu.separation("1") == nil)
        #expect(SettingsMenu.separation("0") == nil)
        #expect(SettingsMenu.separation("high") == nil)
    }

    @Test func everyStatusSymbolExists() {
        let names = [Step.transcribe, .enhance, .recap].map(StatusText.symbol)
            + [StatusText.failedSymbol, StatusText.doneSymbol, "clock", "tray", "circle.fill",
               "arrow.triangle.2.circlepath", "speaker.slash", "circle.dashed",
               // Submenus.
               "power", "person", "person.2", "cpu", "square.and.pencil", "folder", "folder.badge.gearshape",
               "doc.text", "doc.text.fill", "list.bullet.clipboard", "forward.end", "arrow.clockwise", "trash"]
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @MainActor @Test func menuBarIconsLoad() {
        for icon in [MenuBarIcon.idle, .recording, .muted, .processing, .failed] {
            #expect(icon.image?.isTemplate == true)
        }
    }
}

@Suite struct DeleteRecordingTests {
    @Test func partsListOnlyWhatExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("2026.12.04-1604-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let transcript = dir.appendingPathComponent("t.md")
        try Data("x".utf8).write(to: transcript)
        var state = ProcessingState(status: .done, updated_at: "", transcript_path: transcript.path)
        state.recap_path = dir.appendingPathComponent("missing.md").path
        let parts = DeleteRecordingAlert.parts(SessionInfo(id: "2026.12.04-1604", dir: dir, state: state))
        #expect(parts.map(\.name) == ["Recording (audio and working files)", "Transcript", "Enhanced transcript", "Recap"])
        #expect(parts.map { $0.url != nil } == [true, true, false, false])
    }
}
