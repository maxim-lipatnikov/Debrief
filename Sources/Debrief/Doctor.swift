import AVFoundation
import Foundation

enum CheckStatus {
    case ok
    case warn(String)
    case fail(String)
}

struct Check {
    let name: String
    let status: CheckStatus
    let remediation: String?
}

enum DoctorReport {
    static func run(recordingsRoot: URL) -> [Check] {
        [
            checkMicrophone(),
            checkSystemAudio(),
            checkRecordingsRoot(recordingsRoot),
            checkSpeechModels(),
            checkEnhance(),
        ]
    }

    static func checkMicrophone() -> Check {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return Check(name: "microphone", status: .ok, remediation: nil)
        case .notDetermined:
            return Check(
                name: "microphone",
                status: .warn("not yet requested — will prompt on first recording"),
                remediation: "start a recording once; macOS will prompt"
            )
        case .denied, .restricted:
            return Check(
                name: "microphone",
                status: .fail("denied"),
                remediation: "System Settings → Privacy & Security → Microphone → enable for Debrief (or your terminal)"
            )
        @unknown default:
            return Check(name: "microphone", status: .fail("unknown state"), remediation: nil)
        }
    }

    /// There is no public API to query the system-audio-capture TCC state
    /// without side effects, so all we can do is describe the flow.
    static func checkSystemAudio() -> Check {
        Check(
            name: "system audio",
            status: .warn("state unknowable until first use — will prompt on first recording"),
            remediation: "if recordings come out silent: System Settings → Privacy & Security → Screen & System Audio Recording"
        )
    }

    static func checkRecordingsRoot(_ root: URL) -> Check {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return Check(
                name: "recordings folder",
                status: .fail("can't create \(root.path)"),
                remediation: "check permissions on the parent directory"
            )
        }
        guard FileManager.default.isWritableFile(atPath: root.path) else {
            return Check(
                name: "recordings folder",
                status: .fail("\(root.path) is not writable"),
                remediation: "check permissions on the directory"
            )
        }
        return Check(name: "recordings folder", status: .ok, remediation: nil)
    }

    /// Never discover a missing model after an important meeting.
    static func checkSpeechModels() -> Check {
        guard Config.transcription().enabled else {
            return Check(name: "transcription", status: .warn("disabled in config"), remediation: nil)
        }
        if SpeechEngine.modelsDownloaded {
            return Check(name: "transcription", status: .ok, remediation: nil)
        }
        return Check(
            name: "transcription",
            status: .warn("speech models not downloaded yet (~600 MB)"),
            remediation: "they download on first transcription; run `debrief process` once while online"
        )
    }

    /// The model for enhancing must be reachable before a meeting ends.
    static func checkEnhance() -> Check {
        let e = Config.enhancement()
        guard e.enabled else {
            return Check(name: "enhance", status: .warn("off"), remediation: "debrief config set enhance.enabled true")
        }
        if let missing = e.missingGlossary {
            return Check(
                name: "enhance", status: .fail("glossary \(missing.path) does not exist"),
                remediation: "create it, or `debrief config unset enhance.glossary`")
        }
        do {
            let spec = try ModelSpec(parsing: e.model)
            _ = try LLM.backend(for: spec, effort: e.effort)
            let glossary = e.glossary.map { $0.lastPathComponent } ?? "no glossary"
            return Check(name: "enhance (\(spec), \(glossary))", status: .ok, remediation: nil)
        } catch {
            return Check(
                name: "enhance", status: .fail("\(error)"),
                remediation: "debrief config set enhance.model claude-cli:sonnet")
        }
    }

    static func print(_ checks: [Check]) {
        for c in checks {
            let (mark, label): (String, String) = {
                switch c.status {
                case .ok: return ("✓", "ok")
                case .warn(let msg): return ("!", msg)
                case .fail(let msg): return ("✗", msg)
                }
            }()
            Swift.print("\(mark) \(c.name): \(label)")
            if let r = c.remediation {
                Swift.print("    → \(r)")
            }
        }
    }

    /// True if no checks are in a hard-fail state. Warnings don't block.
    static func allOK(_ checks: [Check]) -> Bool {
        checks.allSatisfy {
            if case .fail = $0.status { return false }
            return true
        }
    }
}
