import FileProvider

/// "Talon" under Locations in the Files app (the TalonFiles extension): there while signed in,
/// removed on sign-out together with the files Files kept from it.
enum FilesDomain {
    private static let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("talon"), displayName: "Talon")

    static func update(signedIn: Bool) {
        if signedIn {
            NSFileProviderManager.add(domain) { error in
                if let error { print("Files: \(error.localizedDescription)") }
                refresh()
            }
        } else {
            NSFileProviderManager.removeAllDomains { _ in }
        }
    }

    /// Files lists the folders it has shown again (changes made in the app or elsewhere).
    static func refresh() {
        NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet) { _ in }
    }
}
