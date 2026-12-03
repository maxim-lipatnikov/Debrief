import Foundation

/// Processing status of a recorded session, as shown to the user.
enum ProcessingStatus: String, Codable, Sendable {
    case new
    case processing
    case done
    case failed
}

/// Persisted per-session processing state at `<session>/debrief/state.json`.
/// The filesystem is the queue: a session with meta.json and no state is new.
struct ProcessingState: Codable, Equatable, Sendable {
    var status: ProcessingStatus
    var step: String?
    var error: String?
    var updated_at: String
    var pid: Int32?
    /// Name of the model's Markdown files (without suffix), and the
    /// `file_name` fields it came from.
    var name: String? = nil
    var fields: [String: String]? = nil
    var transcript_path: String?
    var enhanced_path: String? = nil
    var recap_path: String? = nil
    /// Pipeline steps that finished, in order (see `Step`).
    var completed: [String]? = nil

    /// Steps that finished. States written before steps were tracked only
    /// knew about the transcript.
    var completedSteps: [Step] {
        if let completed { return completed.compactMap(Step.init(rawValue:)) }
        return status == .done && transcript_path != nil ? [.transcribe] : []
    }
}

/// A recorded session folder plus its processing state.
struct SessionInfo: Sendable {
    let id: String
    let dir: URL
    let state: ProcessingState?

    var status: ProcessingStatus { state?.status ?? .new }
}

enum SessionStore {
    static func workDir(_ session: URL) -> URL {
        session.appendingPathComponent("debrief", isDirectory: true)
    }

    static func statePath(_ session: URL) -> URL {
        workDir(session).appendingPathComponent("state.json")
    }

    /// Finished sessions under `root`, newest first. A session whose state
    /// says "processing" but whose process is gone is reported as failed.
    static func list(root: URL) -> [SessionInfo] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return
            entries
            .filter { fm.fileExists(atPath: $0.appendingPathComponent("meta.json").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { SessionInfo(id: $0.lastPathComponent, dir: $0, state: readState($0)) }
    }

    /// Find a session by id: "latest", an exact folder name, or a unique
    /// suffix such as "0959" or "12.03-0959".
    static func resolve(_ query: String, root: URL) throws -> SessionInfo {
        let all = list(root: root)
        if query == "latest" {
            guard let first = all.first else { throw StoreError.noSessions(root) }
            return first
        }
        if let exact = all.first(where: { $0.id == query }) { return exact }
        let matches = all.filter { $0.id.hasSuffix(query) }
        switch matches.count {
        case 1: return matches[0]
        case 0: throw StoreError.notFound(query)
        default: throw StoreError.ambiguous(query, matches.map(\.id))
        }
    }

    static func readState(_ session: URL) -> ProcessingState? {
        guard
            let data = try? Data(contentsOf: statePath(session)),
            var state = try? JSONDecoder().decode(ProcessingState.self, from: data)
        else { return nil }
        if state.status == .processing, let pid = state.pid, !isAlive(pid) {
            state.status = .failed
            state.error = "interrupted"
        }
        return state
    }

    static func writeState(_ state: ProcessingState, for session: URL) throws {
        try FileManager.default.createDirectory(
            at: workDir(session), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: statePath(session), options: .atomic)
    }

    static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    enum StoreError: Error, CustomStringConvertible {
        case noSessions(URL)
        case notFound(String)
        case ambiguous(String, [String])

        var description: String {
            switch self {
            case .noSessions(let root): return "no recordings in \(root.path)"
            case .notFound(let q): return "no recording matches \"\(q)\""
            case .ambiguous(let q, let ids):
                return "\"\(q)\" matches several recordings: \(ids.joined(separator: ", "))"
            }
        }
    }
}
