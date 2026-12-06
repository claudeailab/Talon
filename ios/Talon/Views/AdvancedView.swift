import SwiftUI

/// Settings → Advanced: duplicates in the user's own folder, and app tokens for the service
/// in front of the NAS, one per provider.
struct AdvancedView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dav) private var dav
    @State private var editing: SignInToken?
    @State private var dupes: Duplicates?

    var body: some View {
        Form {
            // only when the NAS knows a folder that is this user's alone (and is new enough)
            if let d = dupes, !d.folders.isEmpty {
                Section {
                    NavigationLink {
                        DuplicatesView()
                    } label: {
                        Text("Find duplicates in \(d.folderNames)")
                    }
                    if d.progress.state == "scanning" {
                        LabeledContent("Last search", value: "Searching…")
                    } else if let r = d.result {
                        LabeledContent("Last search", value: DuplicatesView.date(r.at) + " · " + Self.found(d.extraCopies))
                    }
                } header: {
                    Text("Duplicates")
                } footer: {
                    Text("Finds the same file stored more than once in \(d.folders.count == 1 ? "your folder" : "your folders") \(d.folderNames). Only what is yours alone is searched; shared folders are never searched or changed.")
                }
            }
            Section {
                ForEach(session.tokens) { t in
                    Button { editing = t } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).foregroundStyle(.primary)
                                Text(t.headers.count == 1 ? "1 header" : "\(t.headers.count) headers")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { idx in
                    var t = session.tokens
                    t.remove(atOffsets: idx)
                    session.setTokens(t)
                }
                Button("Add token") { editing = SignInToken() }
            } header: {
                Text("Sign-in tokens")
            } footer: {
                Text("Only for a NAS behind a sign-in page (Cloudflare Access, Authentik…). Add the token headers your provider gives you for apps, and Talon gets through without signing in, even during automatic backups. Kept in the Keychain.")
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: dav.map { ObjectIdentifier($0) }) { await loadDupes() }
        .onAppear { Task { await loadDupes() } }            // back from Duplicates: the new result
        .sheet(item: $editing) { t in
            TokenEditor(token: t) { saved in
                var all = session.tokens
                if let i = all.firstIndex(where: { $0.id == saved.id }) { all[i] = saved } else { all.append(saved) }
                session.setTokens(all)
            }
        }
    }
}

extension AdvancedView {
    static func found(_ n: Int) -> String {
        n == 0 ? "none found" : n == 1 ? "1 copy" : "\(n) copies"
    }

    /// Nothing shown when the NAS is older or cannot be reached: the section just stays away.
    func loadDupes() async {
        guard let dav else { return }
        if let d = try? await dav.duplicates() { dupes = d }
    }
}

/// One provider's token: its name and the headers to send (name and value each).
private struct TokenEditor: View {
    @State var token: SignInToken
    let onSave: (SignInToken) -> Void
    @Environment(\.dismiss) private var dismiss

    private var problem: String? {
        if token.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter a name, e.g. the provider's." }
        if token.headers.isEmpty { return "Add at least one header." }
        return token.headers.lazy.compactMap { SignInToken.problem($0) }.first
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. Cloudflare Access", text: $token.name)
                }
                Section {
                    ForEach($token.headers) { $h in
                        VStack(spacing: 10) {
                            LabeledContent("Name") {
                                TextField("e.g. X-Api-Key", text: $h.name)
                                    .font(.callout.monospaced())
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            Divider()
                            LabeledContent("Value") {
                                SecureField("Value", text: $h.value)
                                    .font(.callout.monospaced())
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions {
                            Button(role: .destructive) {
                                token.headers.removeAll { $0.id == h.id }
                            } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                    Button("Add header") { token.headers.append(SignInToken.Header()) }
                } header: {
                    Text("Headers")
                } footer: {
                    if let p = problem, !token.headers.allSatisfy({ $0.name.isEmpty && $0.value.isEmpty }) || !token.name.isEmpty {
                        Text(p).foregroundStyle(.red)
                    } else {
                        Text("Copy them from your provider's instructions for service or API tokens. Values are hidden. Swipe a header left to remove it.")
                    }
                }
            }
            .navigationTitle(token.name.isEmpty ? "New token" : token.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        token.name = token.name.trimmingCharacters(in: .whitespaces)
                        for i in token.headers.indices { token.headers[i].name = token.headers[i].name.trimmingCharacters(in: .whitespaces) }
                        onSave(token)
                        dismiss()
                    }
                    .disabled(problem != nil)
                }
            }
        }
    }
}
