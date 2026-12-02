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
                  text: "New photos & videos are backed up when you open Talon, and in the background when iOS allows it, usually at night while the iPhone charges. iOS decides when; it skips Low Power Mode and apps swiped away in the app switcher. Needs Talon Pro."),
            Topic(title: "NAS behind sign-in",
                  text: "If your NAS is behind a sign-in page (Cloudflare Access, Authentik, Authelia…), automatic backups pause when that sign-in expires, until you open Talon and sign in again. To avoid this, lengthen the session time with your provider, or add an app token from your provider under Settings → Advanced."),
            Topic(title: "Shortcuts automation",
                  text: "Talon adds a Backup Photos action to the Shortcuts app. To back up every time the iPhone charges, in Shortcuts tap Automation → + → Charger → Is Connected → Backup Photos → Run Immediately. Needs Talon Pro."),
        ]),
        ("Files", [
            Topic(title: "Recently deleted",
                  text: "When a shared folder's recycle bin is on, deleted files are kept for 30 days. Tap the bin at the top of Files to restore them or delete them for good."),
            Topic(title: "Searching your files",
                  text: "Pull down a folder to show the search bar. It finds files and folders by name in that folder and everything inside it; on the first screen, in everything you may open."),
            Topic(title: "Sorting",
                  text: "Tap the arrows at the top of a folder to sort by name, date, size or kind, and choose the order. Folders stay on top; Talon remembers your choice for every folder."),
            Topic(title: "Viewing photos",
                  text: "Tap a picture to see it full screen. Swipe left or right for the next or previous one, swipe down to close, pinch or double-tap to zoom, and tap to hide the buttons."),
        ]),
        ("Talon", [
            Topic(title: "Talon Pro and what is free",
                  text: "Talon is free. Browsing, opening, sharing and uploading your files cost nothing; Talon Pro adds automatic camera roll backup. Manage or cancel it in Settings → your name → Subscriptions."),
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
