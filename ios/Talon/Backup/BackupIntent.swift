import AppIntents

/// "Backup Photos with Talon" in the Shortcuts app (the same name as the ready-made shortcut,
/// so typing "Talon" or "Backup" finds it everywhere): run it from an automation (when the iPhone
/// connects to the charger, at a time of day, on arriving home…) to back up new photos
/// without opening Talon.
struct BackupPhotosIntent: AppIntent {
    static var title: LocalizedStringResource = "Backup Photos with Talon"
    static var description = IntentDescription("Sends new photos to your Talon NAS.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // sends new photos itself for about 20 seconds (the time iOS gives a Shortcuts action),
        // the rest is handed to iOS
        let now = Date()
        let work = Task { @MainActor in
            await PhotoBackup.shared.backUpInBackground(sendUntil: now.addingTimeInterval(18), queueUntil: now.addingTimeInterval(24),
                                                        force: true, source: .shortcut)
        }
        // a large video still being sent is stopped in time (it is sent again next time)
        let limit = Task {
            try? await Task.sleep(nanoseconds: 26_000_000_000)
            work.cancel()
        }
        let result = await work.value
        limit.cancel()
        return .result(dialog: "\(PhotoBackup.text(result))")
    }
}

extension PhotoBackup {
    /// What a backup without the app's screens did, in words: nothing is said to be backed up
    /// that was not.
    static func text(_ result: QueueResult) -> String {
        switch result {
        case let .sent(sent, queued, left):
            var parts: [String] = []
            if sent > 0 { parts.append(sent == 1 ? "Backed up 1 new file." : "Backed up \(sent) new files.") }
            if queued > 0 { parts.append(queued == 1 ? "1 more is uploaded by iOS in the background." : "\(queued) more are uploaded by iOS in the background.") }
            if left > 0 { parts.append(left == 1 ? "1 is left for the next backup." : "\(left) are left for the next backup.") }
            if let p = PhotoBackup.shared.problem { parts.append("\(p.title): \(p.text)") }
            return parts.joined(separator: " ")
        case .nothingNew:
            let skipped = PhotoBackup.shared.skipped.count
            return skipped == 0 ? "Everything is backed up already."
                                : "No new photos to send. \(skipped) could not be sent; open Talon → Photos to see why."
        case .off: return "Automatic backup is off."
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
