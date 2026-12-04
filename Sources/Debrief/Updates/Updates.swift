import Foundation

/// New versions are the GitHub releases of the public repository: each has
/// a `Debrief.dmg`. Checking needs no account; installing replaces the app
/// bundle in place. A file downloaded by the app itself is not marked as
/// coming from the internet, so macOS opens the new version without a
/// Gatekeeper prompt (it may ask again for microphone and system audio,
/// since the app is not signed by a registered developer).
enum Updates {
    static let repo = "maxim-lipatnikov/Debrief"
    static let bundleID = "io.github.maxim-lipatnikov.debrief"
    static let page = URL(string: "https://github.com/\(repo)")!

    struct Release: Sendable, Equatable {
        let version: String
        let notes: String
        let page: URL
        let dmg: URL
    }

    enum UpdateError: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            switch self {
            case .failed(let message): return message
            }
        }
    }

    /// The running version, e.g. "1.0.0".
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// The running app bundle; nil for a bare binary (`swift run`), which
    /// has nothing to replace.
    static var appBundle: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    /// The latest published release (drafts and pre-releases are skipped
    /// by GitHub itself).
    static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "accept")
        request.setValue("Debrief", forHTTPHeaderField: "user-agent")
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw UpdateError.failed("no published release found on GitHub") }
        guard status == 200 else { throw UpdateError.failed("GitHub returned \(status)") }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Release {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let tag = json["tag_name"] as? String,
            let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
            let assets = json["assets"] as? [[String: Any]],
            let dmg = assets.first(where: { $0["name"] as? String == "Debrief.dmg" })?["browser_download_url"] as? String,
            let dmgURL = URL(string: dmg)
        else { throw UpdateError.failed("the latest release has no Debrief.dmg") }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", page: page, dmg: dmgURL)
    }

    /// "0.10.0" is newer than "0.9.1"; anything after "-" is ignored.
    static func isNewer(_ version: String, than other: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            let core = v.split(separator: "-").first.map(String.init) ?? v
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(version), b = parts(other)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The bullet points of GitHub's generated notes, without the
    /// "by @user in https://…" tails and commit prefixes such as "feat:".
    static func summary(_ notes: String, limit: Int = 8) -> [String] {
        let prefix = /^[a-z]+(\([^)]*\))?!?:\s*/
        let lines: [String] = notes.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("* ") || line.hasPrefix("- ") else { return nil }
            var text = String(line.dropFirst(2))
            if let by = text.range(of: " by @") { text = String(text[..<by.lowerBound]) }
            text = text.replacing(prefix, with: "")
            return text.isEmpty ? nil : text.prefix(1).uppercased() + text.dropFirst()
        }
        return Array(lines.prefix(limit))
    }

    /// Download the release and put it in place of `app`. The running copy
    /// keeps working until it restarts.
    static func install(_ release: Release, over app: URL) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("debrief-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let (file, response) = try await URLSession.shared.download(from: release.dmg)
        // A file:// URL (used in tests) has no HTTP status.
        guard (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true else {
            throw UpdateError.failed("the download failed")
        }
        let dmg = work.appendingPathComponent("Debrief.dmg")
        try fm.moveItem(at: file, to: dmg)

        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try await tool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mount.path, dmg.path])
        let fresh = work.appendingPathComponent("Debrief.app")
        do {
            let mounted = mount.appendingPathComponent("Debrief.app")
            let info = NSDictionary(contentsOf: mounted.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleIdentifier"] as? String == bundleID else {
                throw UpdateError.failed("the download does not contain Debrief")
            }
            try await tool("/usr/bin/ditto", [mounted.path, fresh.path])
        } catch {
            try? await tool("/usr/bin/hdiutil", ["detach", "-quiet", mount.path])
            throw error
        }
        try? await tool("/usr/bin/hdiutil", ["detach", "-quiet", mount.path])
        do {
            _ = try fm.replaceItemAt(app, withItemAt: fresh)
        } catch {
            throw UpdateError.failed("could not replace \(app.path): \(error.localizedDescription)")
        }
    }

    private static func tool(_ path: String, _ arguments: [String]) async throws {
        let out = try await Subprocess.run(
            URL(fileURLWithPath: path), arguments: arguments, stdin: "",
            environment: ProcessInfo.processInfo.environment, timeout: 300)
        guard out.status == 0 else {
            throw UpdateError.failed("\(URL(fileURLWithPath: path).lastPathComponent) failed: \(out.stderr.suffix(200))")
        }
    }
}
