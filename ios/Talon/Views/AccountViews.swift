import SwiftUI

/// The password was changed on the NAS: enter the new one (checked before it is saved).
struct PasswordSheet: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var backup: PhotoBackup
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password).textContentType(.password)
                } header: {
                    Text(session.account?.user ?? "")
                } footer: {
                    Text("Your NAS no longer accepts the saved password. Enter the current password of this Talon user.")
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
                Section {
                    Button { Task { await save() } } label: {
                        HStack { Spacer(); if busy { ProgressView() } else { Text("Save").bold() }; Spacer() }
                    }
                    .disabled(password.isEmpty || busy)
                }
            }
            .navigationTitle("Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func save() async {
        guard let a = session.account else { return }
        busy = true
        error = nil
        defer { busy = false }
        let check = DavClient(account: a, password: password, access: session.access, base: session.route ?? a.server)
        defer { check.close() }
        do {
            _ = try await check.list([])
            session.setPassword(password)
            if backup.problem == .password { backup.setProblem(nil) }
            dismiss()
        } catch DavError.http(401, _) {
            error = "Wrong password."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A second address of the same NAS: Talon uses the home address on the home network
/// when it answers, and the other one elsewhere, and switches by itself.
struct AddressView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dav) private var dav
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @State private var trust: (url: URL, fingerprint: String)?
    @State private var gate: URL?
    @State private var confirmRemove = false
    /// iOS is asking whether Talon may use the local network
    @State private var asking = false

    var body: some View {
        Form {
            if let a = session.account {
                Section {
                    row(a.server)
                    if let second = a.second { row(second) }
                } header: {
                    Text("Addresses")
                } footer: {
                    Text(a.second == nil
                         ? "Add the NAS's other address: at home its address on your network (e.g. https://192.168.1.50), or the one you use away from home. Talon then picks the right one by itself."
                         : "Talon uses the home network address whenever it answers, and the other one elsewhere.")
                }
                if a.second == nil {
                    Section {
                        TextField("https://192.168.1.50", text: $text)
                            .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button { Task { await add(pin: nil) } } label: {
                            HStack { Spacer(); if busy { ProgressView() } else { Text("Check and add").bold() }; Spacer() }
                        }
                        .disabled(Account.normalize(text) == nil || busy)
                    } header: {
                        Text("Second address")
                    } footer: {
                        if Account.normalize(text)?.scheme?.lowercased() == "http" {
                            Text(Account.plainText).foregroundStyle(.orange)
                        } else if asking {
                            Text("Tap Allow when iOS asks whether Talon may find devices on your local network.")
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Text("Talon first checks, without your password, that this address leads to the same NAS.")
                        }
                    }
                } else {
                    Section {
                        Button("Remove the second address", role: .destructive) { confirmRemove = true }
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("Home & away")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove the second address?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { session.setSecond(nil, pin: nil, nasID: nil) }
        }
        .sheet(item: $gate) { url in
            GateSignIn(server: url) { cookie, expires in
                var a = session.access
                a.cookie = cookie
                a.cookieExpires = expires
                session.setAccess(a)
                Task { await add(pin: trust?.fingerprint) }
            }
        }
        .alert("Trust this address?", isPresented: Binding(get: { trust != nil && !busy && gate == nil }, set: { if !$0 { trust = nil } })) {
            Button("Trust") { if let t = trust { Task { await add(pin: t.fingerprint) } } }
            Button("Cancel", role: .cancel) { trust = nil }
        } message: {
            Text("\(trust?.url.host ?? "") uses Talon's own certificate. Check that its fingerprint matches the one under Settings → Network in Talon:\n\n\(trust?.fingerprint ?? "")")
        }
    }

    private func row(_ url: URL) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.absoluteString).lineLimit(1)
                Text(Account.isLocal(url) ? "Home network" : "Internet").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let route = session.route, Account.same(route, url) {
                Text("In use").font(.caption.bold()).foregroundStyle(.green)
            }
        }
    }

    private func add(pin: String?) async {
        guard let a = session.account, let url = Account.normalize(text), let dav else { return }
        if Account.same(url, a.server) {
            error = "That is the address Talon uses already."
            return
        }
        busy = true
        error = nil
        defer { busy = false }
        // the first time, iOS asks whether Talon may use the local network: wait for the answer
        if Account.isLocal(url) {
            let reach = await LocalNetwork.reach(url) { asking = true }
            asking = false
            if reach == .notAllowed {
                error = LocalNetwork.notAllowedText
                return
            }
        }
        var b = a
        b.second = url
        b.secondPin = pin
        let probe = DavClient(account: b, password: "", access: session.access, base: url)
        defer { probe.close() }
        do {
            // the same NAS on both addresses (asked without the password)
            guard let here = try await dav.identify() else {
                error = "Update Talon on your NAS to the latest version first."
                return
            }
            let there = try await probe.identify()
            guard there == here else {
                error = there == nil ? "This address does not lead to a Talon NAS." : "This address leads to another Talon NAS."
                return
            }
            // and the password works there
            if let pw = Keychain.get("password") {
                let check = DavClient(account: b, password: pw, access: session.access, base: url)
                defer { check.close() }
                _ = try await check.list([])
            }
            trust = nil
            text = ""
            session.setSecond(url, pin: pin, nasID: here)
        } catch DavError.untrusted(let fp) {
            trust = (url, fp)
        } catch DavError.signIn(denied: false) {
            gate = url
        } catch {
            self.error = error.localizedDescription
        }
    }
}
