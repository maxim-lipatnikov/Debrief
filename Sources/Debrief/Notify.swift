import AppKit
import UserNotifications

/// Notifications sent as Debrief (its name and icon), with a file or folder
/// to open on click. Only the running app can do that; the command line, and
/// the app when macOS refuses, falls back to osascript.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = Notifier()
    /// Set once at app launch, before anything is sent.
    nonisolated(unsafe) private(set) static var inApp = false

    /// Called by the menu bar app at launch: asks for permission once, so
    /// macOS shows its prompt now and not in the middle of a meeting.
    static func start() {
        inApp = true
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error { Log.info("notifications: \(error.localizedDescription)") }
            else if !granted { Log.info("notifications are turned off for Debrief") }
        }
    }

    // Shown even while the menu is open.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let path = response.notification.request.content.userInfo["open"] as? String else { return }
        await MainActor.run { _ = NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }
}

/// Best-effort user-visible notification; `open` is shown on click.
func notifyUser(title: String, body: String, open: URL? = nil) {
    guard Notifier.inApp else { return osascriptNotify(title: title, body: body) }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    if let open { content.userInfo = ["open": open.path] }
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request) { error in
        guard let error else { return }
        Log.info("notification not sent as Debrief: \(error.localizedDescription)")
        osascriptNotify(title: title, body: body)
    }
}

private func osascriptNotify(title: String, body: String) {
    func quoted(_ s: String) -> String {
        "\""
            + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    let script = "display notification \(quoted(body)) with title \(quoted(title))"
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-e", script]
    try? task.run()
}
