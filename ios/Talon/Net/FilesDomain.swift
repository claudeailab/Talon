import FileProvider

/// "Talon" under Locations in the Files app (the TalonFiles extension): there while signed in,
/// removed on sign-out together with the files Files kept from it.
enum FilesDomain {
    private static let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("talon"), displayName: "Talon")

    static func update(signedIn: Bool) {
        if signedIn {
            NSFileProviderManager.add(domain) { error in
                if let error { print("Files: \(error.localizedDescription)") }
                // a new sign-in or NAS: Files lists the folders again
                NSFileProviderManager(for: domain)?.signalEnumerator(for: .rootContainer) { _ in }
            }
        } else {
            NSFileProviderManager.removeAllDomains { _ in }
        }
    }
}
