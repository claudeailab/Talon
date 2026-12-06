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
    @State private var help = false
    @State private var allowed = PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading
    @State private var refreshStatus = UIApplication.shared.backgroundRefreshStatus
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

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
                Text(backup.automatic ? "New photos & videos are backed up when you open Talon, and in the background while the iPhone charges, when iOS allows it. Talon tells you when a backup in the background is done." : "Sorted by year and month. Originals are always backed up; turn on Live Photos and Edited Versions to add them next to the originals.")
            }
            Section {
                if backup.running {
                    Button(role: .destructive) { backup.stop() } label: { centered("Stop") }
                } else {
                    Button {
                        Task {
                            allowed = await PhotoBackup.authorize()
                            if let dav, allowed { backup.start(dav, byUser: true) }
                        }
                    } label: { centered("Back up now") }
                    .disabled(backup.folder.isEmpty || (!backup.pictures && !backup.videos))
                }
            } footer: {
                Text("You can leave the app: what is left goes on in the background.")
            }
            if backup.automatic {
                Section {
                    if let blocked = backgroundBlocked {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(blocked, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            if refreshStatus != .available {
                                Button("Open Settings") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    NavigationLink { BackgroundLogView() } label: {
                        HStack {
                            Label("Background backups", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Text(lastBackground).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("When iOS last let Talon back up without the app open, and what it did.")
                }
            }
            if !Pro.free {
                Section {
                    Link(destination: Pro.manage) { Label("Manage subscription", systemImage: "creditcard") }
                }
            }
            }
        }
        .navigationTitle("Photo backup")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { help = true } label: { Image(systemName: "questionmark.circle") }
                    .accessibilityLabel("Help")
            }
        }
        .sheet(isPresented: $help) { HelpView() }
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
            refreshStatus = UIApplication.shared.backgroundRefreshStatus
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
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
                    if let dav { backup.start(dav, byUser: true) }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    /// why iOS will not run backups in the background now, or nil
    private var backgroundBlocked: String? {
        switch refreshStatus {
        case .denied: return "Background App Refresh is off, so Talon can't back up in the background. Turn it on for Talon (Open Settings), and under General → Background App Refresh."
        case .restricted: return "Background App Refresh is not allowed on this iPhone (Screen Time or a profile), so Talon can't back up in the background."
        default: break
        }
        if lowPower { return "Low Power Mode is on: iOS doesn't run background backups until it is off." }
        return nil
    }

    /// the newest entry of the background log, short
    private var lastBackground: String {
        guard let e = BackgroundLog.load().first else { return "None yet" }
        return e.date.formatted(.relative(presentation: .named))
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
                Text("Talon is free. Browsing, opening, sharing and uploading your files cost nothing; Talon Pro adds camera roll backup.")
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
    @State private var problem: String?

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
                    guard let dav, !n.isEmpty else { return }
                    if let bad = FolderView.badName(n) { problem = bad; return }
                    do { try await dav.makeFolder(path + [n]); await load() } catch { problem = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Something went wrong", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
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
                    if let dav { backup.start(dav, retrySkipped: true, byUser: true) }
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

/// What the backups without the app open did, one line per day, newest first (BackgroundLog).
struct BackgroundLogView: View {
    @State private var entries = BackgroundLog.load()

    var body: some View {
        List {
            Section {
                ForEach(BackgroundLog.stretches(entries)) { st in
                    NavigationLink {
                        StretchView(stretch: st)
                    } label: {
                        StretchRow(stretch: st)
                    }
                }
                if entries.isEmpty {
                    Text("None yet").foregroundStyle(.secondary)
                }
            } footer: {
                Text("One line per day; tap one to see each run. Kept for \(BackgroundLog.keepDays) days on this iPhone. iOS decides when Talon may run in the background: usually while the iPhone charges, mostly at night, and not in Low Power Mode or after Talon was swiped away in the app switcher. A backup you start in Talon goes on after you leave the app.")
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("To back up at a moment you choose, use the action \u{201C}Backup Photos with Talon\u{201D} in a Shortcuts automation.")
            }
        }
        .navigationTitle("Background backups")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            entries = BackgroundLog.load()
        }
    }
}

/// One day of background backups: what was sent, what is left, how it ran.
private struct StretchRow: View {
    let stretch: BackgroundLog.Stretch

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(stretch.title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(stretch.times).font(.caption).foregroundStyle(.secondary)
            }
            summary.font(.caption)
            Text("\(stretch.sources) · \(stretch.runs.count == 1 ? "1 run" : "\(stretch.runs.count) runs")")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var summary: Text {
        let st = stretch
        if let p = st.problem { return Text(p.text).foregroundColor(.orange) }
        guard st.counted else { return Text(st.runs[0].text).foregroundColor(.secondary) }
        if st.sent + st.queued == 0 {
            return Text(st.left == 0 ? "Everything is backed up" : "Nothing new sent").foregroundColor(.secondary)
        }
        var t = Text("\(st.sent) backed up").foregroundColor(.green)
        if st.queued > 0 { t = t + Text(" · \(st.queued) by iOS").foregroundColor(.secondary) }
        if let left = st.left, left > 0 { t = t + Text(" · \(left) left").foregroundColor(.secondary) }
        return t
    }
}

/// A day opened: the totals, and each run.
private struct StretchView: View {
    let stretch: BackgroundLog.Stretch

    var body: some View {
        let st = stretch
        List {
            if st.counted {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(st.sent)").font(.largeTitle.bold()).monospacedDigit()
                            Text("backed up").foregroundStyle(.secondary)
                        }
                        Text("\(st.sources), \(st.times)").font(.subheadline).foregroundStyle(.secondary)
                        if let left = st.left, let lib = st.library, lib > 0 {
                            ProgressView(value: Double(max(0, lib - left)), total: Double(lib))
                        }
                        HStack(spacing: 8) {
                            tile("\(st.runs.count)", st.runs.count == 1 ? "Run" : "Runs")
                            tile("\(st.queued)", "By iOS")
                            tile(st.left.map { "\($0)" } ?? "–", "Left")
                        }
                        if let n = st.toGo {
                            Text("At this pace, about \(n) more \(n == 1 ? "day" : "days").")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            Section {
                ForEach(st.runs) { r in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.date.formatted(date: .omitted, time: .shortened)).font(.subheadline.weight(.semibold)).monospacedDigit()
                            Text(r.source.title).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        run(r)
                    }
                }
            } header: {
                Text("Runs")
            } footer: {
                Text("\u{201C}by iOS\u{201D}: handed to iOS, which finishes sending them after the run. \u{201C}Left\u{201D}: not on the NAS yet, including what iOS is still sending.")
            }
        }
        .navigationTitle(st.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func run(_ r: BackgroundLog.Entry) -> some View {
        if let sent = r.sent {
            let queued = r.queued ?? 0
            Text(queued > 0 ? "\(sent) + \(queued) by iOS" : "\(sent)")
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        } else {
            Text(r.text).font(.caption)
                .foregroundStyle(r.failed == true ? Color.orange : Color.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }
}
