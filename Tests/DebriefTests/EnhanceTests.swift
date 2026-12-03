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

/// Answers by upper-casing each line, then a fixed speakers line.
struct FakeLLM: LLMBackend {
    var names = #"SPEAKERS: {"s1": "Anna", "s2": null}"#
    var mangle: @Sendable (Int, String) -> String? = { _, text in text.uppercased() }

    func complete(system: String, prompt: String) async throws -> String {
        let lines = prompt.split(separator: "\n").compactMap { line -> String? in
            let close = line.firstIndex(of: "]")!
            let id = Int(line[line.index(after: line.startIndex)..<close])!
            let text = line[line.index(after: close)...].split(separator: ":", maxSplits: 1)[1]
                .trimmingCharacters(in: .whitespaces)
            return mangle(id, text).map { "[\(id)] \($0)" }
        }
        return (lines + [names]).joined(separator: "\n")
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
        let result = try await Enhancer(llm: FakeLLM(), modelName: "fake", glossary: nil)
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

    @Test func fieldsAreAskedForAndParsed() async throws {
        #expect(!Enhancer.systemPrompt(me: "Alex", style: "x", glossary: nil).contains("FIELDS:"))
        let prompt = Enhancer.systemPrompt(me: "Alex", style: "x", glossary: nil, fields: ["title", "topic"])
        #expect(prompt.contains(#"keys "title", "topic""#))
        let reply = "[0] hi\nSPEAKERS: {\"s1\": \"Sam\"}\nFIELDS: {\"title\": \"Release planning\", \"topic\": \"\", \"x\": \"y\"}"
        #expect(Enhancer.parseFields(reply, names: ["title", "topic"]) == ["title": "Release planning"])
        #expect(Enhancer.parseNames(reply, ids: ["s1"]) == ["s1": "Sam"])
        #expect(Enhancer.parseFields(reply, names: []).isEmpty)

        var llm = FakeLLM()
        llm.names = "SPEAKERS: {}\nFIELDS: {\"title\": \"Kickoff\"}"
        var enhancer = Enhancer(llm: llm, modelName: "fake", glossary: nil)
        enhancer.fields = ["title"]
        let result = try await enhancer.enhance(transcript(["hello"]))
        #expect(result.fields == ["title": "Kickoff"])
        #expect(result.transcript.fields == ["title": "Kickoff"])
    }

    @Test func systemPromptWrapsStyleAndGlossary() {
        let prompt = Enhancer.systemPrompt(me: "Alex", style: "  Be brief.\n", glossary: "Jira is a tracker.")
        #expect(prompt.contains("Speaker \"me\" is Alex"))
        #expect(prompt.contains("## How to edit\n\nBe brief.\n\n## Glossary and context\n\nJira is a tracker."))
        #expect(!Enhancer.systemPrompt(me: "Alex", style: "x", glossary: nil).contains("Glossary and context"))
    }

    @Test func parsingIgnoresChatter() {
        let reply = "Here you go:\n[3] one\n  [4]   two  \nnot a line\n[x] bad\n[3] duplicate"
        #expect(Enhancer.parseCorrections(reply) == [3: "one", 4: "two"])
        let named = "[0] {not json}\nSPEAKERS: ```json {\"s1\":\"Sam\",\"s9\":\"X\",\"s2\":\"\"} ```"
        #expect(Enhancer.parseNames(named, ids: ["s1", "s2"]) == ["s1": "Sam"])
        #expect(Enhancer.parseNames(#"{"s1": "Sam"}"#, ids: ["s1"]).isEmpty)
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

    @Test func promptsFallBackToDefault() {
        #expect(Prompts.defaultText("enhance") == Prompts.enhanceDefault)
        #expect(Prompts.defaultText("nope") == nil)
        #expect(Prompts.load("nope-\(UUID().uuidString)").isEmpty)
    }

}

@Suite struct RecapTests {
    let transcript = Transcript(
        created_at: "", asr_model: "asr",
        speakers: ["me": "Alex", "s1": "Sam"],
        utterances: [
            Utterance(speaker: "me", start_ms: 0, end_ms: 4000, text: "Let's review the release."),
            Utterance(speaker: "s1", start_ms: 65_000, end_ms: 70_000, text: "It ships on Friday."),
        ])

    struct EchoLLM: LLMBackend {
        func complete(system: String, prompt: String) async throws -> String {
            "\n### Decisions\n- Ship on Friday.\n\n"
        }
    }

    @Test func rendersTimestampedNamedLines() {
        #expect(Recapper.render(transcript) == "[0:00] Alex: Let's review the release.\n[1:05] Sam: It ships on Friday.")
    }

    @Test func systemPromptWrapsInstructionsAndGlossary() {
        let prompt = Recapper.systemPrompt(instructions: " List decisions.\n", glossary: "Sam: PM")
        #expect(prompt.contains("## Instructions\n\nList decisions.\n\n## Glossary and context\n\nSam: PM"))
        #expect(!Recapper.systemPrompt(instructions: "x", glossary: nil).contains("Glossary"))
    }

    @Test func recapIsTrimmedAndFramed() async throws {
        let (body, fields) = try await Recapper(llm: EchoLLM(), glossary: nil).recap(transcript)
        #expect(body == "### Decisions\n- Ship on Friday.")
        #expect(fields.isEmpty)
        let context = TranscriptWriter.Context(
            sessionId: "2026.12.03-0959", sessionDir: URL(fileURLWithPath: "/r"),
            start: Date(timeIntervalSince1970: 0), durationSeconds: 70, captureStatus: nil)
        let text = TranscriptWriter.renderRecap(
            body, transcript: transcript, context: context, model: "fake",
            transcriptName: "2026-12-03 09-59 (enhanced).md")
        #expect(text.contains("transcript: \"[[2026-12-03 09-59 (enhanced)]]\""))
        #expect(text.contains("  - \"Alex\"\n  - \"Sam\""))
        #expect(text.hasSuffix("---\n\n### Decisions\n- Ship on Friday.\n"))
    }

    @Test func glossaryTemplateExamplesNeverReachTheModel() {
        #expect(Glossary.text(Glossary.template) == nil)
        let mine = Glossary.template + "## People\n- Kim: designer\n"
        let text = Glossary.text(mine) ?? ""
        #expect(text.contains("- Kim: designer") && !text.contains("Sam Lee") && !text.contains("<!--"))
        #expect(Glossary.text("- Atlas: reporting tool") == "- Atlas: reporting tool")
    }

    @Test func recapAsksForFieldsAndStripsThem() {
        #expect(Recapper.systemPrompt(instructions: "x", glossary: nil, fields: ["title"]).contains("FIELDS:"))
        #expect(!Recapper.systemPrompt(instructions: "x", glossary: nil).contains("FIELDS:"))
        let reply = "### Decisions\n- Ship on Friday.\n\nFIELDS: {\"title\": \"Release review\"}\n"
        let (body, fields) = Recapper.split(reply, fields: ["title"])
        #expect(body == "### Decisions\n- Ship on Friday.")
        #expect(fields == ["title": "Release review"])
        #expect(Recapper.split(reply, fields: []).0.hasSuffix("}"))
    }

    @Test func recapStepAndFileName() {
        #expect(Plan.from(.enhance).steps(enabled: [.transcribe, .enhance, .recap], completed: []) == [.enhance, .recap])
        #expect(Plan.auto.steps(enabled: [.transcribe, .recap], completed: [.transcribe]) == [.recap])
        #expect(Prompts.defaultText("recap") == Prompts.recapDefault)
    }
}
