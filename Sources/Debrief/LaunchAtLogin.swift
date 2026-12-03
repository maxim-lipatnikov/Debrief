import Foundation
import ServiceManagement

/// Launch at login through SMAppService, which registers the app bundle as a
/// login item (visible in System Settings → General → Login Items). Only
/// available when running from Debrief.app, not from a bare `swift run`.
@MainActor
enum LaunchAtLogin {
    enum State {
        case unavailable
        case enabled
        case disabled
    }

    static var state: State {
        guard isBundled else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval: return .enabled
        default: return .disabled
        }
    }

    static func toggle() throws {
        switch state {
        case .unavailable: return
        case .enabled: try SMAppService.mainApp.unregister()
        case .disabled: try SMAppService.mainApp.register()
        }
    }

    private static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }
}
