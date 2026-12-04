import Foundation
import Testing

@testable import Debrief

struct UpdateTests {
    @Test func comparesVersionsByNumber() {
        #expect(Updates.isNewer("0.10.0", than: "0.9.1"))
        #expect(Updates.isNewer("1.0", than: "0.9.9"))
        #expect(Updates.isNewer("0.2.0", than: "0.1.9"))
        #expect(!Updates.isNewer("0.1.0", than: "0.1.0"))
        #expect(!Updates.isNewer("0.1", than: "0.1.0"))
        #expect(!Updates.isNewer("0.1.0", than: "0.2.0"))
        #expect(!Updates.isNewer("0.1.0-test", than: "0.1.0"))
    }

    @Test func parsesTheLatestRelease() throws {
        let json = """
            {"tag_name": "v0.2.0", "html_url": "https://github.com/o/r/releases/tag/v0.2.0", "body": "notes",
             "assets": [{"name": "other.zip", "browser_download_url": "https://x/other.zip"},
                        {"name": "Debrief.dmg", "browser_download_url": "https://x/Debrief.dmg"}]}
            """
        let release = try Updates.parse(Data(json.utf8))
        #expect(release.version == "0.2.0")
        #expect(release.dmg.absoluteString == "https://x/Debrief.dmg")
        #expect(release.notes == "notes")
    }

    @Test func releaseWithoutDMGIsAnError() {
        let json = #"{"tag_name": "v0.2.0", "html_url": "https://x", "assets": []}"#
        #expect(throws: Updates.UpdateError.self) { try Updates.parse(Data(json.utf8)) }
    }

    @Test func summarizesGeneratedNotes() {
        let notes = """
            ## What's Changed
            * feat: step submenus with a description by @sam in https://github.com/o/r/pull/1
            * fix(menu): reliable relaunch by @sam in https://github.com/o/r/pull/2
            * Plain line

            **Full Changelog**: https://github.com/o/r/compare/v0.1.0...v0.2.0
            """
        #expect(Updates.summary(notes) == ["Step submenus with a description", "Reliable relaunch", "Plain line"])
    }

    /// Installs a real DMG over a copy of an app. Runs only with
    /// DEBRIEF_UPDATE_DMG pointing at a built Debrief.dmg.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DEBRIEF_UPDATE_DMG"] != nil))
    func installsFromADMG() async throws {
        let dmg = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEBRIEF_UPDATE_DMG"]!)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("debrief-test-\(UUID().uuidString)")
        let app = dir.appendingPathComponent("Debrief.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try "old".write(to: app.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }
        let release = Updates.Release(version: "9.9.9", notes: "", page: Updates.page, dmg: dmg)
        try await Updates.install(release, over: app)
        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/debrief").path))
        #expect(!FileManager.default.fileExists(atPath: app.appendingPathComponent("old.txt").path))
    }
}
