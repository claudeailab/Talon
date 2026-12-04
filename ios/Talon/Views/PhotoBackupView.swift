import AppIntents
import Photos
import SwiftUI
import UIKit

/// Back up the camera roll to a folder on the NAS.
struct PhotoBackupView: View {
    @EnvironmentObject private var backup: PhotoBackup
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var pro: Pro
    @Environment(\.dav) private var dav
    @State private var choosing = false
    @State private var allowed = PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading

    var body: some View {
        Form {
            if !pro.active {
                paywall
            } else {
            if let problem = backup.problem {
                Section { problemView(problem) }
            }
            Section {
                status
                if !backup.skipped.isEmpty {
                    NavigationLink { SkippedView() } label: {
                        Label(backup.skipped.count == 1 ? "1 not backed up" : "\(backup.skipped.count) not backed up",
                              systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section {
                Button { choosing = true } label: {
                    HStack {
                        Label("Folder", systemImage: "folder")
                        Spacer()
                        Text(backup.folder.isEmpty ? "Choose" : backup.folder.joined(separator: " / "))
                            .foregroundStyle(backup.folder.isEmpty ? Color.accentColor : .secondary).lineLimit(1)
                    }
                }
                .disabled(backup.running)
                Toggle(isOn: $backup.pictures) { Label("Backup Photos", systemImage: "photo") }
                    .disabled(backup.running)
                Toggle(isOn: $backup.videos) { Label("Backup Videos", systemImage: "film") }
                    .disabled(backup.running)
                Toggle(isOn: $backup.livePhotos) { Label("Backup Live Photos", systemImage: "livephoto") }
                    .disabled(backup.running || !backup.pictures)
                Toggle(isOn: $backup.edited) { Label("Backup Edited Versions", systemImage: "slider.horizontal.3") }
                    .disabled(backup.running)
                Toggle(isOn: $backup.automatic) { Label("Backup Automatically", systemImage: "arrow.clockwise") }
            } header: {
                Text("Settings")
            } footer: {
                Text(backup.automatic ? "New photos & videos are backed up when you open Talon, and in the background when iOS allows it. Talon tells you when a backup in the background is done." : "Sorted by year and month. Originals are always backed up; Live Photos and edits are added next to them.")
            }
            Section {
                if backup.running {
                    Button(role: .destructive) { backup.stop() } label: { centered("Stop") }
                } else {
                    Button {
                        Task {
                            allowed = await PhotoBackup.authorize()
                            if let dav, allowed { backup.start(dav) }
                        }
                    } label: { centered("Back up now") }
                    .disabled(backup.folder.isEmpty || (!backup.pictures && !backup.videos))
                }
            } footer: {
                Text("You can leave the app: what is left goes on in the background.")
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("In Shortcuts, add the action \u{201C}Backup Photos\u{201D} to an automation, e.g. when your iPhone starts charging, to back up without opening Talon.")
            }
            if !Pro.free {
                Section {
                    Link(destination: Pro.manage) { Label("Manage subscription", systemImage: "creditcard") }
                }
            }
            }
        }
        .navigationTitle("Photo backup")
        .alert("Talon Pro", isPresented: Binding(get: { pro.error != nil }, set: { if !$0 { pro.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(pro.error ?? "")
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                FolderPicker(path: [], title: "Choose a folder") { picked in
                    backup.folder = picked
                    choosing = false
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
            }
            .environment(\.dav, dav)
        }
        .task(id: pro.active) {
            // ask for the photos only with Talon Pro (backup is what needs them); the counts need them
            guard pro.active else { return }
            allowed = await PhotoBackup.authorize()
            await backup.refreshCounts(session.account)
        }
        // back from the iPhone's Settings: access may have been allowed there
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard pro.active else { return }
            let now = PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading
            if now != allowed {
                allowed = now
                Task { await backup.refreshCounts(session.account) }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(tint).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline)
                    Text(subline).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if !allowed {
                // refused earlier: only the iPhone's Settings can change it
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.bordered)
            }
            if backup.state == .running {
                ProgressView(value: Double(backup.done), total: Double(max(backup.total, 1)))
                if !backup.current.isEmpty { Text(backup.current).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            } else if backup.state == .preparing {
                ProgressView()
            }
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch backup.state {
        case .failed: return "exclamationmark.triangle.fill"
        case .running, .preparing: return "arrow.up.circle.fill"
        default: return backup.inLibrary > 0 && backup.backedUp >= backup.inLibrary ? "checkmark.circle.fill" : "photo.on.rectangle.angled"
        }
    }

    private var tint: Color {
        switch backup.state {
        case .failed: return .orange
        case .running, .preparing: return .accentColor
        default: return backup.inLibrary > 0 && backup.backedUp >= backup.inLibrary ? .green : .secondary
        }
    }

    private var headline: String {
        switch backup.state {
        case .preparing: return "Looking for new photos…"
        case .running: return "Uploading \(min(backup.done + 1, backup.total)) of \(backup.total)"
        case .failed: return "The backup stopped"
        default:
            if !allowed { return "No access to your photos" }
            if backup.folder.isEmpty { return "Choose a folder on the NAS" }
            return backup.backedUp >= backup.inLibrary ? "All photos are backed up" : "\(backup.inLibrary - backup.backedUp) not backed up yet"
        }
    }

    private var subline: String {
        if case let .failed(text) = backup.state { return text }
        var s = "\(backup.backedUp) of \(backup.inLibrary) backed up"
        if backup.waiting > 0 { s += " · \(backup.waiting) uploading in the background" }
        if let last = backup.lastRun { s += " · last \(last.formatted(date: .abbreviated, time: .shortened))" }
        return allowed ? s : "Allow it under Settings → Talon → Photos."
    }

    @ViewBuilder
    private func problemView(_ p: PhotoBackup.Problem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(p.title, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text(p.text).font(.subheadline)
            HStack {
                switch p {
                case .signIn:
                    Button("Sign in") { session.signInPrompt = true }.buttonStyle(.borderedProminent)
                case .password:
                    Button("Enter password") { session.passwordPrompt = true }.buttonStyle(.borderedProminent)
                case .certificate:
                    EmptyView()
                }
                Button("Try again") {
                    backup.setProblem(nil)
                    if let dav { backup.start(dav) }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private func centered(_ text: String) -> some View {
        HStack { Spacer(); Text(text).bold(); Spacer() }
    }

    // MARK: Talon Pro

    /// What Talon Pro is, its price and length, Subscribe, Restore, and the terms (App Store rules).
    @ViewBuilder
    private var paywall: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("Talon Pro", systemImage: "star.circle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                Text("Talon is free. Browsing, opening, sharing and uploading your files cost nothing; Talon Pro adds automatic camera roll backup.")
            }
            .padding(.vertical, 4)
        }
        Section {
            Button { Task { await pro.subscribe() } } label: {
                centered(pro.product.map { "Subscribe for \($0.displayPrice) a month" } ?? "Subscribe")
            }
            .disabled(pro.busy)
            Button { Task { await pro.restore() } } label: { centered("Restore purchases") }
                .disabled(pro.busy)
        } footer: {
            Text("Payment is charged to your Apple ID. The subscription renews automatically unless you cancel it at least 24 hours before the end of the month, in Settings → your name → Subscriptions.")
        }
        Section {
            Link("Terms of Use", destination: Pro.terms)
            Link("Privacy Policy", destination: Pro.privacy)
        }
    }

}

/// Folders only, with "Use this folder"; the top level lists the shared folders.
struct FolderPicker: View {
    let path: [String]
    let title: String
    /// the button's text ("Move here"); "Use <folder>" when nil
    var action: String? = nil
    /// folders that can't be chosen (moving a folder into itself)
    var excluded: Set<[String]> = []
    let onPick: ([String]) -> Void
    @Environment(\.dav) private var dav
    @State private var folders: [DavItem]?
    @State private var error: String?
    @State private var newFolder = false
    @State private var name = ""

    var body: some View {
        List {
            if let folders {
                ForEach(folders.filter { !excluded.contains($0.path) }) { f in
                    NavigationLink {
                        FolderPicker(path: f.path, title: f.name, action: action, excluded: excluded, onPick: onPick)
                    } label: {
                        Label(f.name, systemImage: path.isEmpty ? FolderView.topIcon(f.name) : "folder.fill")
                    }
                }
                if folders.isEmpty { Text(path.isEmpty ? "No folders yet" : "No folders here").foregroundStyle(.secondary) }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !path.isEmpty {
                ToolbarItem(placement: .bottomBar) {
                    Button { onPick(path) } label: { Text(action ?? "Use \(path.last ?? "this folder")").bold() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { name = ""; newFolder = true } label: { Image(systemName: "folder.badge.plus") }
                }
            }
        }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Name", text: $name)
            Button("Create") {
                Task {
                    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let dav, !n.isEmpty, !n.contains("/") else { return }
                    do { try await dav.makeFolder(path + [n]); await load() } catch { self.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task { await load() }
    }

    private func load() async {
        guard let dav else { return }
        do { folders = try await dav.list(path).filter(\.isDir) } catch { self.error = error.localizedDescription }
    }
}

/// The photos and videos that were not backed up, and why; tried again on every backup.
struct SkippedView: View {
    @EnvironmentObject private var backup: PhotoBackup
    @Environment(\.dav) private var dav
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(backup.skipped) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(s.name).lineLimit(1)
                            Spacer()
                            if s.size > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: s.size, countStyle: .file)).foregroundStyle(.secondary)
                            }
                        }
                        Text(s.reason).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("The rest of the backup goes on without them.")
            }
            Section {
                Button {
                    if let dav { backup.start(dav, retrySkipped: true) }
                    dismiss()
                } label: {
                    HStack { Spacer(); Text("Try again now").bold(); Spacer() }
                }
                .disabled(backup.running)
            }
        }
        .navigationTitle("Not backed up")
        .navigationBarTitleDisplayMode(.inline)
    }
}
