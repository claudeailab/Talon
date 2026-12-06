import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var backup: PhotoBackup
    @State private var confirm = false
    @State private var help = false

    var body: some View {
        Form {
            if let a = session.account {
                Section("Connected to") {
                    LabeledContent("NAS", value: (session.route ?? a.server).absoluteString)
                    LabeledContent("User", value: a.user)
                    NavigationLink {
                        AddressView()
                    } label: {
                        LabeledContent("Home & away", value: a.second == nil ? "One address" : "Two addresses")
                    }
                    if let pin = a.pin {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Trusted certificate")
                            Text(pin).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                Section {
                    Link(destination: session.route ?? a.server) { Label("Open Talon in Safari", systemImage: "safari") }
                }
                Section {
                    NavigationLink {
                        AdvancedView()
                    } label: {
                        LabeledContent("Advanced", value: session.tokens.isEmpty ? "" : session.tokens.count == 1 ? "1 token" : "\(session.tokens.count) tokens")
                    }
                }
            }
            Section {
                Button { help = true } label: { Label("Help", systemImage: "questionmark.circle") }
            }
            Section {
                Button("Sign out", role: .destructive) { confirm = true }
            } footer: {
                Text("Talon for iPhone \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $help) { HelpView() }
        .confirmationDialog("Sign out of this NAS?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                backup.stop()
                BackgroundUploader.shared.cancelAll()     // they would go on with the old sign-in
                session.signOut()
            }
        } message: {
            Text("Your files on the NAS stay. Photo backup remembers what was uploaded.")
        }
    }

}
