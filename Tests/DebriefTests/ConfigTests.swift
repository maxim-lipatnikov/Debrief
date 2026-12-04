import Foundation
import Testing

@testable import Debrief

@Suite final class ConfigFileTests {
    private let dir: URL
    private let file: ConfigFile

    init() {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("debrief-config-\(UUID().uuidString)", isDirectory: true)
        file = ConfigFile(url: dir.appendingPathComponent("config.json"))
    }

    deinit {
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func glossaryBecomesContextWithoutReplacingOne() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try file.setRaw("glossary", "~/notes/terms.md")
        try Data("old".utf8).write(to: dir.appendingPathComponent("glossary.md"))
        Config.migrateGlossary(file: file, folder: dir)
        #expect(file.string("context") == "~/notes/terms.md")
        #expect(file.value("glossary") == nil)
        #expect(try String(contentsOf: dir.appendingPathComponent("context.md"), encoding: .utf8) == "old")

        try Data("another".utf8).write(to: dir.appendingPathComponent("glossary.md"))
        Config.migrateGlossary(file: file, folder: dir)
        #expect(try String(contentsOf: dir.appendingPathComponent("context.md"), encoding: .utf8) == "old")
    }

    @Test func missingFileMeansEverythingUnset() {
        #expect(file.value("name") == nil)
        #expect(file.bool("transcript.enabled") == nil)
    }

    @Test func setParsesValuesByKind() throws {
        try file.set("name", to: "Alex")
        try file.set("transcript.enabled", to: "off")
        try file.set("transcript.diarization_threshold", to: "0,7")
        #expect(file.string("name") == "Alex")
        #expect(file.bool("transcript.enabled") == false)
        #expect(file.number("transcript.diarization_threshold") == 0.7)
    }

    @Test func dottedKeysNestAndUnsetPrunesEmptyObjects() throws {
        try file.set("transcript.dir", to: "~/Notes")
        let json = try file.load()
        #expect((json["transcript"] as? [String: Any])?["dir"] as? String == "~/Notes")
        try file.unset("transcript.dir")
        #expect(try file.load().isEmpty)
    }

    @Test func rejectsUnknownKeysAndBadValues() {
        #expect(throws: ConfigFile.ConfigError.self) { try file.set("nope", to: "1") }
        #expect(throws: ConfigFile.ConfigError.self) { try file.set("transcript.enabled", to: "maybe") }
        #expect(throws: ConfigFile.ConfigError.self) {
            try file.set("transcript.diarization_threshold", to: "high")
        }
    }

    @Test func unknownKeysInTheFileArePreserved() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"future": {"x": 1}}"#.utf8).write(to: file.url)
        try file.set("name", to: "Alex")
        let json = try file.load()
        #expect((json["future"] as? [String: Any])?["x"] as? Int == 1)
    }

    @Test func malformedFileIsReportedNotOverwritten() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: file.url)
        #expect(throws: ConfigFile.ConfigError.self) { try file.set("name", to: "Alex") }
        #expect(try String(contentsOf: file.url, encoding: .utf8) == "{ not json")
    }
}
