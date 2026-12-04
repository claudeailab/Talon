import AppIntents

/// "Backup Photos" in the Shortcuts app: run it from an automation (when the iPhone
/// connects to the charger, at a time of day, on arriving home…) to back up new photos
/// without opening Talon. It hands them to iOS, which uploads them in the background.
struct BackupPhotosIntent: AppIntent {
    static var title: LocalizedStringResource = "Backup Photos"
    static var description = IntentDescription("Sends new photos to your Talon NAS.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await PhotoBackup.shared.queueNewPhotos(until: Date().addingTimeInterval(20), force: true)
        return .result(dialog: "\(Self.text(result))")
    }

    /// What happened, in words: nothing is said to be backed up that was not.
    @MainActor
    static func text(_ result: PhotoBackup.QueueResult) -> String {
        switch result {
        case .queued(let n):
            return n == 1 ? "Sending 1 new file to your NAS. iOS uploads it in the background."
                          : "Sending \(n) new files to your NAS. iOS uploads them in the background."
        case .nothingNew:
            let skipped = PhotoBackup.shared.skipped.count
            return skipped == 0 ? "Everything is backed up already."
                                : "No new photos to send. \(skipped) could not be sent; open Talon → Photos to see why."
        case .off: return "Photo backup is off."
        case .busy: return "A backup is running already."
        case .noFolder: return "Choose a backup folder in Talon first (Photos → Folder)."
        case .noPro: return "Photo backup needs Talon Pro. Open Talon → Photos to subscribe."
        case .noAccess: return "Talon may not read your photos. Allow it under Settings → Privacy & Security → Photos."
        case .notSignedIn: return "Talon is not connected to a NAS. Open Talon to connect."
        case .failed(let message):
            if let p = PhotoBackup.shared.problem { return "\(p.title): \(p.text) Open Talon to continue." }
            return "Backup failed: \(message)"
        }
    }
}

struct TalonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: BackupPhotosIntent(), phrases: ["Backup Photos with \(.applicationName)"])
    }
}
