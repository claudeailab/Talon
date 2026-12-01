import SwiftUI

/// Settings → Advanced: app tokens for the service in front of the NAS, one per provider.
struct AdvancedView: View {
    @EnvironmentObject private var session: Session
    @State private var editing: SignInToken?

    var body: some View {
        Form {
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
        .sheet(item: $editing) { t in
            TokenEditor(token: t) { saved in
                var all = session.tokens
                if let i = all.firstIndex(where: { $0.id == saved.id }) { all[i] = saved } else { all.append(saved) }
                session.setTokens(all)
            }
        }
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
