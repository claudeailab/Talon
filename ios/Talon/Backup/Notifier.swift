import UIKit
import UserNotifications

/// Notifications about photo backups that ran without the app open: done, or paused.
enum Notifier {
    /// Asks once (iOS shows the question the first time only).
    static func ask() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Shows a notification now; one with the same id replaces the earlier one.
    static func post(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: photos uploaded while the app was in the background

    private static let doneKey = "backup.bgDone"

    /// One more photo or video arrived on the NAS by a background upload.
    static func countUpload() { countUploads(1) }

    static func countUploads(_ n: Int) {
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: doneKey) + n, forKey: doneKey)
    }

    /// After iOS finished the background uploads: one notification with how many arrived.
    @MainActor
    static func postSummary() {
        let n = UserDefaults.standard.integer(forKey: doneKey)
        UserDefaults.standard.set(0, forKey: doneKey)
        guard n > 0, UIApplication.shared.applicationState != .active else { return }
        post(id: "backup.done", title: "Photo backup",
             body: n == 1 ? "Backed up 1 new photo or video to your NAS." : "Backed up \(n) new photos and videos to your NAS.")
    }

    /// The app is open: what arrived meanwhile is visible there, no notification needed.
    static func resetSummary() {
        UserDefaults.standard.set(0, forKey: doneKey)
    }
}
