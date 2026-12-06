import SwiftUI

/// Help: short questions; tap one for its answer.
struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    private struct Topic: Identifiable {
        let title: String
        let text: String
        var id: String { title }
    }

    private let sections: [(String, [Topic])] = [
        ("Photo backup", [
            Topic(title: "Backup automatically",
                  text: "New photos & videos are backed up when you open Talon, and in the background when iOS allows it, usually at night while the iPhone charges. iOS decides when; it skips Low Power Mode and apps swiped away in the app switcher. Photos → Background backups shows when it last ran and what it did. Needs Talon Pro."),
            Topic(title: "NAS behind sign-in",
                  text: "If your NAS is behind a sign-in page (Cloudflare Access, Authentik, Authelia…), automatic backups pause when that sign-in expires, until you open Talon and sign in again. To avoid this, lengthen the session time with your provider, or add an app token from your provider under Settings → Advanced."),
            Topic(title: "Shortcuts",
                  text: "Talon adds the action \u{201C}Backup Photos with Talon\u{201D} to the Shortcuts app; search for Talon to find it. You can run it yourself or from an automation, e.g. when the iPhone starts charging. Needs Talon Pro."),
            Topic(title: "Leaving the app during a backup",
                  text: "You can leave Talon while it backs up. On iOS 26 and later the backup goes on and iOS shows its progress; on earlier versions what is left is handed to iOS, which uploads it when it sees fit. Talon sends a notification when it is done, if you allow notifications."),
            Topic(title: "Not backed up",
                  text: "A photo or video that can't be sent (e.g. refused as too large at the address in use) is skipped and the rest goes on. Photos → Not backed up lists them and why. One refused as too large is tried again over your other address (Settings → Home & away), or when you tap Try again now; others on every backup."),
            Topic(title: "Live Photos and edits",
                  text: "Originals are always backed up. Turn on Backup Live Photos to also keep the moving part (IMG_0001.MOV next to IMG_0001.HEIC), and Backup Edited Versions to also keep your edits (IMG_E0001.HEIC)."),
            Topic(title: "Backup paused",
                  text: "When the NAS no longer accepts your password, or the sign-in page in front of it wants you again, backups pause and the Photos tab says what to do. Talon also sends a notification when this happens in the background."),
        ]),
        ("Files", [
            Topic(title: "Recently deleted",
                  text: "When a shared folder's recycle bin is on, deleted files are kept for 30 days. Tap the bin at the top of Files to restore them or delete them for good."),
            Topic(title: "Duplicates",
                  text: "Settings → Advanced → Find duplicates searches the folder that is yours alone for files stored more than once. Talon suggests which copy to keep; tap another to keep that one instead. Nothing changes until you move the copies, and they go to Recently deleted, with Undo. Shared folders are never searched or changed. If you have no folder of your own, the section says so."),
            Topic(title: "Searching your files",
                  text: "Pull down a folder to show the search bar. It finds files and folders by name in that folder and everything inside it; on the first screen, in everything you may open."),
            Topic(title: "Sorting",
                  text: "Tap the arrows at the top of a folder to sort by name, date, size or kind, and choose the order. Folders stay on top; Talon remembers your choice for every folder."),
            Topic(title: "Viewing photos and videos",
                  text: "Tap a picture or video to see it full screen; videos play while they load. Swipe left or right for the next or previous one, swipe down to close, pinch or double-tap to zoom, and tap to hide the buttons. The buttons at the bottom share it, save it to Photos or delete it."),
            Topic(title: "Rename, move, copy, save",
                  text: "Touch and hold a file or folder to share, save it to Photos, rename, move, copy or delete it; this also works in search results. Tap the check mark at the top to select several: the bar at the bottom shares, saves, moves, copies or deletes them all."),
            Topic(title: "From other apps",
                  text: "In any app's Share sheet, choose Talon to save photos, videos or files to a folder on your NAS. Your NAS also shows in the Files app under Locations, as Talon, while you are signed in."),
            Topic(title: "Same name",
                  text: "When you upload something whose name is already in the folder, Talon asks: Keep both (the new one gets a number), Replace, or Skip. Photos you upload keep their original name and date when Talon may read your photos."),
        ]),
        ("Talon", [
            Topic(title: "Talon Pro and what is free",
                  text: "Talon is free. Browsing, opening, sharing and uploading your files cost nothing; Talon Pro adds camera roll backup. Manage or cancel it in Settings → your name → Subscriptions."),
            Topic(title: "Home & away",
                  text: "Under Settings → Home & away, add your NAS's second address: its address on your home network, or the one you use away from home. Talon uses the home address when it answers and the other one elsewhere, and switches by itself. It checks that both lead to the same NAS before sending your password."),
            Topic(title: "Password changed",
                  text: "When the password of your Talon user changes on the NAS, Talon asks for the new one. You don't need to sign out."),
            Topic(title: "Can't connect?",
                  text: "Check the NAS address (the one you open Talon with in a browser), that WebDAV is on under Services in Talon, and your user name and password. Away from home, the NAS must be reachable from the internet."),
        ]),
    ]

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections, id: \.0) { section in
                    Section(section.0) {
                        ForEach(section.1) { t in
                            DisclosureGroup(t.title) {
                                Text(t.text).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
