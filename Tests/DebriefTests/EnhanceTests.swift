import Foundation
import Testing

@testable import Debrief

@Suite struct ModelSpecTests {
    @Test func parsesBackendAndModel() throws {
        let spec = try ModelSpec(parsing: "claude-cli:sonnet")
        #expect(spec == ModelSpec(backend: "claude-cli", model: "sonnet"))
        #expect(spec.description == "claude-cli:sonnet")
    }

    @Test func modelIsOptionalAndMayContainColons() throws {
        #expect(try ModelSpec(parsing: "claude-cli").model == nil)
        #expect(try ModelSpec(parsing: "openrouter:anthropic/claude:beta").model == "anthropic/claude:beta")
    }

    @Test func rejectsEmptyAndUnknown() throws {
        #expect(throws: LLMError.self) { try ModelSpec(parsing: " ") }
        #expect(throws: LLMError.self) { try LLM.backend(for: ModelSpec(backend: "nope", model: nil)) }
        #expect(throws: LLMError.self) { try LLM.backend(for: ModelSpec(backend: "claude-cli", model: nil), effort: "huge") }
    }

    @Test func claudeResultParsing() throws {
        let ok = Subprocess.Output(status: 0, stdout: #"{"is_error":false,"result":"hi"}"#, stderr: "")
        #expect(try ClaudeCLI.parse(ok) == "hi")
        let err = Subprocess.Output(status: 1, stdout: #"{"is_error":true,"result":"Not logged in"}"#, stderr: "")
        #expect(throws: LLMError.self) { try ClaudeCLI.parse(err) }
        let junk = Subprocess.Output(status: 127, stdout: "", stderr: "command not found")
        #expect(throws: LLMError.self) { try ClaudeCLI.parse(junk) }
    }
}

@Suite struct PlanTests {
    let both: [Step] = [.transcribe, .enhance]

    @Test func autoSkipsFinishedSteps() {
        #expect(Plan.auto.steps(enabled: both, completed: []) == both)
        #expect(Plan.auto.steps(enabled: both, completed: [.transcribe]) == [.enhance])
        #expect(Plan.auto.steps(enabled: [.transcribe], completed: [.transcribe]).isEmpty)
    }

    @Test func explicitPlans() {
        #expect(Plan.force.steps(enabled: [.transcribe], completed: both) == [.transcribe])
        #expect(Plan.only(.enhance).steps(enabled: [.transcribe], completed: []) == [.enhance])
        #expect(Plan.from(.transcribe).steps(enabled: both, completed: both) == both)
        #expect(Plan.from(.transcribe).steps(enabled: [.transcribe], completed: []) == [.transcribe])
    }

    @Test func legacyStateCountsTranscriptAsDone() {
        let legacy = ProcessingState(
            status: .done, step: nil, error: nil, updated_at: "", pid: nil, transcript_path: "/t.md")
        #expect(legacy.completedSteps == [.transcribe])
        var tracked = legacy
        tracked.completed = ["transcribe", "enhance"]
        #expect(tracked.completedSteps == both)
    }
}

/// Answers correction prompts by upper-casing each line, and naming prompts
/// with a fixed JSON object.
struct FakeLLM: LLMBackend {
    var names = #"{"s1": "Anna", "s2": null}"#
    var mangle: @Sendable (Int, String) -> String? = { _, text in text.uppercased() }

    func complete(system: String, prompt: String) async throws -> String {
        if system.contains("identify the speakers") { return "Sure:\n" + names }
        let toEdit = prompt.components(separatedBy: "Lines to edit:\n").last!
        return toEdit.split(separator: "\n").compactMap { line -> String? in
            let close = line.firstIndex(of: "]")!
            let id = Int(line[line.index(after: line.startIndex)..<close])!
            let text = line[line.index(after: close)...].split(separator: ":", maxSplits: 1)[1]
                .trimmingCharacters(in: .whitespaces)
            return mangle(id, text).map { "[\(id)] \($0)" }
        }.joined(separator: "\n")
    }
}

@Suite struct EnhancerTests {
    func transcript(_ texts: [String]) -> Transcript {
        Transcript(
            created_at: "", asr_model: "asr",
            speakers: ["me": "Me", "s1": "Speaker 1", "s2": "Speaker 2"],
            utterances: texts.enumerated().map { i, t in
                Utterance(speaker: ["me", "s1", "s2"][i % 3], start_ms: i * 1000, end_ms: i * 1000 + 900, text: t)
            })
    }

    @Test func correctsLinesAndNamesSpeakers() async throws {
        let input = transcript(["hi all", "good morning, everyone", "lets start with jira"])
        let result = try await Enhancer(llm: FakeLLM(), modelName: "fake", glossary: nil, maxChunkChars: 40)
            .enhance(input)
        #expect(result.transcript.utterances.map(\.text) == ["HI ALL", "GOOD MORNING, EVERYONE", "LETS START WITH JIRA"])
        #expect(result.transcript.utterances.map(\.start_ms) == input.utterances.map(\.start_ms))
        #expect(result.transcript.speakers == ["me": "Me", "s1": "Anna", "s2": "Speaker 2"])
        #expect(result.transcript.enhanced_by == "fake")
        #expect(result.keptOriginal == 0)
    }

    @Test func keepsOriginalWhenLineIsMissingOrShrunk() async throws {
        let long = "this is a fairly long remark that the model must not shorten"
        let input = transcript(["first", long, "third"])
        let llm = FakeLLM(mangle: { id, text in
            switch id {
            case 0: return nil  // dropped
            case 1: return "short"  // summarized
            default: return text
            }
        })
        let result = try await Enhancer(llm: llm, modelName: "fake", glossary: nil).enhance(input)
        #expect(result.transcript.utterances.map(\.text) == ["first", long, "third"])
        #expect(result.keptOriginal == 2)
    }

    @Test func chunksRespectSizeAndOrder() {
        let input = transcript(Array(repeating: String(repeating: "a", count: 100), count: 10))
        let chunks = Enhancer.chunks(input.utterances, speakers: input.speakers, maxChars: 300)
        #expect(chunks.flatMap { $0 } == Array(0..<10))
        #expect(chunks.allSatisfy { $0.count <= 3 })
    }

    @Test func parsingIgnoresChatter() {
        let reply = "Here you go:\n[3] one\n  [4]   two  \nnot a line\n[x] bad\n[3] duplicate"
        #expect(Enhancer.parseCorrections(reply) == [3: "one", 4: "two"])
        #expect(Enhancer.parseNames(#"```json {"s1":"Sam","s9":"X","s2":""} ```"#, ids: ["s1", "s2"]) == ["s1": "Sam"])
        #expect(Enhancer.parseNames("no idea", ids: ["s1"]).isEmpty)
    }

    @Test func acceptance() {
        #expect(Enhancer.accept(original: "ok", corrected: "OK."))
        #expect(Enhancer.accept(original: "Uh, um.", corrected: ""))
        #expect(!Enhancer.accept(original: "this was a meaningful remark", corrected: ""))
        let forty = String(repeating: "x", count: 40)
        #expect(Enhancer.accept(original: forty, corrected: String(repeating: "y", count: 30)))
        #expect(!Enhancer.accept(original: forty, corrected: String(repeating: "y", count: 10)))
        #expect(!Enhancer.accept(original: forty, corrected: String(repeating: "y", count: 80)))
    }

    @Test func mergesConsecutiveLinesOfOneSpeaker() {
        let lines = [
            Utterance(speaker: "s1", start_ms: 0, end_ms: 1000, text: "one"),
            Utterance(speaker: "s1", start_ms: 5000, end_ms: 6000, text: "two"),
            Utterance(speaker: "me", start_ms: 7000, end_ms: 8000, text: "three"),
            Utterance(speaker: "s1", start_ms: 9000, end_ms: 10000, text: "four"),
            Utterance(speaker: "s1", start_ms: 200_000, end_ms: 201_000, text: "five"),
        ]
        let merged = Enhancer.mergeTurns(lines, maxMs: 180_000)
        #expect(merged.map(\.text) == ["one two", "three", "four", "five"])
        #expect(merged[0].start_ms == 0 && merged[0].end_ms == 6000)
    }

    @Test func fillerOnlyLinesAreDropped() async throws {
        let input = transcript(["uh", "good morning, everyone", "um"])
        let llm = FakeLLM(mangle: { _, text in text.count < 5 ? "" : text })
        let result = try await Enhancer(llm: llm, modelName: "fake", glossary: nil).enhance(input)
        #expect(result.transcript.utterances.map(\.text) == ["good morning, everyone"])
    }

    @Test func enhancedFileName() {
        let url = URL(fileURLWithPath: "/notes/2026-12-03 09-59.md")
        #expect(Processor.enhancedName(for: url) == "2026-12-03 09-59 (enhanced).md")
    }
}
