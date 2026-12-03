import Foundation
import Testing

@testable import Debrief

@Suite struct TranscriptBuilderTests {
    private func words(_ text: String, from start: Double, step: Double = 0.4) -> [Word] {
        text.split(separator: " ").enumerated().map { i, w in
            Word(text: String(w), start: start + Double(i) * step, end: start + Double(i) * step + 0.3)
        }
    }

    @Test func wordsTakeTheSpeakerOfTheCoveringTurn() {
        let ws = words("one two three four", from: 0, step: 1)
        let turns = [
            SpeakerTurn(speaker: "A", start: 0, end: 1.9),
            SpeakerTurn(speaker: "B", start: 2, end: 4),
        ]
        let labels = TranscriptBuilder.assignSpeakers(ws, turns: turns).map(\.1)
        #expect(labels == ["A", "A", "B", "B"])
    }

    @Test func wordsOutsideAnyTurnTakeTheNearestOne() {
        let ws = [Word(text: "late", start: 10, end: 10.3)]
        let turns = [
            SpeakerTurn(speaker: "A", start: 0, end: 2),
            SpeakerTurn(speaker: "B", start: 8, end: 9.5),
        ]
        #expect(TranscriptBuilder.assignSpeakers(ws, turns: turns).map(\.1) == ["B"])
    }

    @Test func groupingSplitsOnSpeakerChangeAndLongPauses() {
        let a = words("hello there", from: 0).map { ($0, "A") }
        let b = words("hi", from: 1).map { ($0, "B") }
        let a2 = words("after a pause", from: 10).map { ($0, "A") }
        let utterances = TranscriptBuilder.group(a + b + a2)
        #expect(utterances.map(\.speaker) == ["A", "B", "A"])
        #expect(utterances.map(\.text) == ["hello there", "hi", "after a pause"])
        #expect(utterances[2].start_ms == 10_000)
    }

    @Test func echoOfRemoteSpeechIsDroppedFromTheMic() {
        let remote = [Utterance(speaker: "s1", start_ms: 1000, end_ms: 5000, text: "The market is up again today")]
        let echo = Utterance(speaker: "me", start_ms: 1200, end_ms: 5100, text: "the market is up again")
        let own = Utterance(speaker: "me", start_ms: 1500, end_ms: 4000, text: "I think this is interesting")
        let kept = TranscriptBuilder.dropEchoes(mic: [echo, own], remote: remote)
        #expect(kept == [own])
    }

    @Test func sameWordsFarApartInTimeAreNotEcho() {
        let remote = [Utterance(speaker: "s1", start_ms: 0, end_ms: 2000, text: "let us start the meeting")]
        let mic = [Utterance(speaker: "me", start_ms: 60_000, end_ms: 62_000, text: "let us start the meeting")]
        #expect(TranscriptBuilder.dropEchoes(mic: mic, remote: remote) == mic)
    }

    @Test func remoteSpeakersAreNumberedByFirstAppearance() {
        let t = TranscriptBuilder.build(
            micWords: words("my turn", from: 5),
            systemWords: words("first", from: 0) + words("second", from: 10),
            turns: [
                SpeakerTurn(speaker: "S7", start: 0, end: 1),
                SpeakerTurn(speaker: "S2", start: 9, end: 12),
            ],
            meLabel: "Alex", asrModel: "test"
        )
        #expect(t.utterances.map(\.speaker) == ["s1", "me", "s2"])
        #expect(t.speakers == ["me": "Alex", "s1": "Speaker 1", "s2": "Speaker 2"])
    }

    @Test func noMicSpeechMeansNoMeSpeaker() {
        let t = TranscriptBuilder.build(
            micWords: [], systemWords: words("only remote", from: 0), turns: [],
            meLabel: "Alex", asrModel: "test")
        #expect(t.speakers["me"] == nil)
        #expect(t.utterances.count == 1)
    }
}

@Suite final class SessionStoreTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("debrief-store-\(UUID().uuidString)", isDirectory: true)
        for id in ["2026.12.01-0930", "2026.12.02-1100", "2026.12.03-0930"] {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: dir.appendingPathComponent("meta.json"))
        }
        // A folder without meta.json is not a session.
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Transcripts"), withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func listsSessionsNewestFirst() {
        let ids = SessionStore.list(root: root).map(\.id)
        #expect(ids == ["2026.12.03-0930", "2026.12.02-1100", "2026.12.01-0930"])
        #expect(SessionStore.list(root: root).allSatisfy { $0.status == .new })
    }

    @Test func resolvesLatestExactAndUniqueSuffix() throws {
        #expect(try SessionStore.resolve("latest", root: root).id == "2026.12.03-0930")
        #expect(try SessionStore.resolve("1100", root: root).id == "2026.12.02-1100")
        #expect(try SessionStore.resolve("2026.12.01-0930", root: root).id == "2026.12.01-0930")
        #expect(throws: (any Error).self) { try SessionStore.resolve("0930", root: root) }
        #expect(throws: (any Error).self) { try SessionStore.resolve("2359", root: root) }
    }

    @Test func processingWithADeadPidReadsAsInterrupted() throws {
        let dir = root.appendingPathComponent("2026.12.02-1100")
        let state = ProcessingState(
            status: .processing, step: "asr", error: nil, updated_at: "", pid: 999_999,
            transcript_path: nil)
        try SessionStore.writeState(state, for: dir)
        let read = SessionStore.readState(dir)
        #expect(read?.status == .failed)
        #expect(read?.error == "interrupted")
    }
}

@Suite struct TranscriptWriterTests {
    @Test func rendersFrontMatterAndSpeakerLines() {
        let t = Transcript(
            created_at: "", asr_model: "parakeet-tdt-0.6b-v3",
            speakers: ["me": "Alex", "s1": "Speaker 1"],
            utterances: [
                Utterance(speaker: "s1", start_ms: 2000, end_ms: 4000, text: "Hi."),
                Utterance(speaker: "me", start_ms: 3_725_000, end_ms: 3_726_000, text: "Bye."),
            ])
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 3; c.hour = 9; c.minute = 59
        let start = Calendar.current.date(from: c)!
        let md = TranscriptWriter.render(
            t,
            context: .init(
                sessionId: "x", sessionDir: URL(fileURLWithPath: "/tmp/x"), start: start,
                durationSeconds: 3726, captureStatus: "recovered"))
        #expect(md.contains("date: 2026-12-03\ntime: \"09:59\"\nduration: \"1:02:06\""))
        #expect(md.contains("speakers:\n  - \"Speaker 1\"\n  - \"Alex\""))
        #expect(md.contains("capture: recovered"))
        #expect(md.contains("**Speaker 1** [0:02]: Hi."))
        #expect(md.contains("**Alex** [1:02:05]: Bye."))
        #expect(TranscriptWriter.fileName(for: start) == "2026-12-03 09-59.md")
    }
}
