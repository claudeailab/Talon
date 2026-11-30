import AppIntents

/// "Back up photos" in the Shortcuts app: run it from an automation (when the iPhone
/// connects to the charger, at a time of day, on arriving home…) to back up new photos
/// without opening Talon. It hands them to iOS, which uploads them in the background.
struct BackupPhotosIntent: AppIntent {
    static var title: LocalizedStringResource = "Back up photos"
    static var description = IntentDescription("Sends new photos from this iPhone to your Talon NAS.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let backup = PhotoBackup.shared
        if !Pro.shared.active {
            return .result(dialog: "Photo backup needs Talon Pro. Open Talon → Photos to subscribe.")
        }
        if backup.folder.isEmpty {
            return .result(dialog: "Choose a backup folder in Talon first (Photos → Folder).")
        }
        let n = await backup.queueNewPhotos(until: Date().addingTimeInterval(20), force: true)
        if n == 0 { return .result(dialog: "No new photos to back up.") }
        return .result(dialog: "Backing up \(n) new photo\(n == 1 ? "" : "s").")
    }
}

struct TalonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: BackupPhotosIntent(), phrases: ["Back up photos with \(.applicationName)"])
    }
}
