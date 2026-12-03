import Foundation

/// A recognized word on the session clock (seconds from session start).
struct Word: Codable, Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
}

/// A span where the diarizer heard one remote speaker, on the session clock.
struct SpeakerTurn: Equatable, Sendable {
    let speaker: String
    let start: Double
    let end: Double
}

/// One paragraph of speech by one speaker. Property names are the JSON schema.
struct Utterance: Codable, Equatable, Sendable {
    let speaker: String
    let start_ms: Int
    let end_ms: Int
    let text: String
}

/// The local (layer 1) transcript of a session, stored as
/// `<session>/debrief/transcript.json`. `speakers` maps speaker ids used in
/// `utterances` to display labels.
struct Transcript: Codable, Equatable, Sendable {
    var schema_version = 1
    let created_at: String
    let asr_model: String
    let speakers: [String: String]
    let utterances: [Utterance]
    /// Set on the enhanced copy (layer 2): the model that corrected it.
    var enhanced_by: String? = nil
    /// Set on the enhanced copy: values the model gave for the `file_name`
    /// fields, e.g. ["title": "Release planning"].
    var fields: [String: String]? = nil
}

/// Pure transcript assembly: speaker assignment, echo removal, grouping.
enum TranscriptBuilder {
    static let meId = "me"

    /// Label each system-track word with the remote speaker whose turn covers
    /// the word's midpoint, falling back to the nearest turn.
    static func assignSpeakers(_ words: [Word], turns: [SpeakerTurn]) -> [(Word, String)] {
        guard !turns.isEmpty else { return words.map { ($0, "remote") } }
        return words.map { word in
            let mid = (word.start + word.end) / 2
            if let covering = turns.first(where: { $0.start <= mid && mid <= $0.end }) {
                return (word, covering.speaker)
            }
            let nearest = turns.min {
                distance(mid, $0) < distance(mid, $1)
            }!
            return (word, nearest.speaker)
        }
    }

    private static func distance(_ t: Double, _ turn: SpeakerTurn) -> Double {
        t < turn.start ? turn.start - t : t - turn.end
    }

    /// Group labeled words into utterances: a new one starts on a speaker
    /// change, a pause longer than `maxGap`, or after a sentence end once the
    /// current utterance is longer than `maxDuration` seconds.
    static func group(
        _ labeled: [(Word, String)], maxGap: Double = 3, maxDuration: Double = 45
    ) -> [Utterance] {
        var out: [Utterance] = []
        var current: [Word] = []
        var speaker = ""

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            out.append(
                Utterance(
                    speaker: speaker,
                    start_ms: Int((first.start * 1000).rounded()),
                    end_ms: Int((last.end * 1000).rounded()),
                    text: current.map(\.text).joined(separator: " ")
                ))
            current = []
        }

        for (word, who) in labeled {
            if let last = current.last {
                let sentenceEnded = last.text.last.map { ".?!".contains($0) } ?? false
                let long = last.end - current[0].start > maxDuration
                if who != speaker || word.start - last.end > maxGap || (sentenceEnded && long) {
                    flush()
                }
            }
            speaker = who
            current.append(word)
        }
        flush()
        return out
    }

    /// With speakers instead of headphones, echo cancellation can let remote
    /// speech leak into the mic track, where it is recognized a second time.
    /// Drop a mic utterance when most of its words also appear in remote
    /// speech that overlaps it in time.
    static func dropEchoes(
        mic: [Utterance], remote: [Utterance], slackMs: Int = 2000, threshold: Double = 0.6
    ) -> [Utterance] {
        mic.filter { m in
            let micTokens = tokens(m.text)
            guard micTokens.count >= 3 else { return true }
            let overlapping = remote.filter {
                $0.start_ms <= m.end_ms + slackMs && m.start_ms <= $0.end_ms + slackMs
            }
            guard !overlapping.isEmpty else { return true }
            let remoteTokens = Set(overlapping.flatMap { tokens($0.text) })
            let shared = micTokens.filter { remoteTokens.contains($0) }.count
            return Double(shared) / Double(micTokens.count) < threshold
        }
    }

    static func tokens(_ text: String) -> [String] {
        // Case and accents folded, so the two tracks' spellings of one word match.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Assemble the final transcript. Remote speakers are renamed
    /// "Speaker 1", "Speaker 2", ... in order of first appearance.
    static func build(
        micWords: [Word], systemWords: [Word], turns: [SpeakerTurn],
        meLabel: String, asrModel: String, createdAt: Date = Date()
    ) -> Transcript {
        let mic = group(micWords.map { ($0, meId) })
        let remoteRaw = group(assignSpeakers(systemWords, turns: turns))

        var rename: [String: String] = [:]
        var speakers: [String: String] = [meId: meLabel]
        for u in remoteRaw where rename[u.speaker] == nil {
            let id = "s\(rename.count + 1)"
            rename[u.speaker] = id
            speakers[id] = "Speaker \(rename.count)"
        }
        let remote = remoteRaw.map {
            Utterance(speaker: rename[$0.speaker]!, start_ms: $0.start_ms, end_ms: $0.end_ms, text: $0.text)
        }

        let merged = (dropEchoes(mic: mic, remote: remote) + remote)
            .sorted { ($0.start_ms, $0.end_ms) < ($1.start_ms, $1.end_ms) }
        if mic.isEmpty { speakers[meId] = nil }

        return Transcript(
            created_at: ISO8601DateFormatter().string(from: createdAt),
            asr_model: asrModel,
            speakers: speakers,
            utterances: merged
        )
    }
}
