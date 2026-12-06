import SwiftUI

/// Settings → Advanced → Duplicates: the same file stored more than once in the user's own
/// folder (the NAS decides which folder that is: one nobody else may open). The NAS searches,
/// suggests which copy to keep, and moves the extra copies to Recently deleted when asked.
struct DuplicatesView: View {
    @Environment(\.dav) private var dav
    @EnvironmentObject private var session: Session
    @State private var info: Duplicates?
    @State private var error: String?
    @State private var keep: [String: Int] = [:]        // the user's choice per group
    @State private var skip = Set<String>()             // groups left as they are
    @State private var confirm = false
    @State private var justFixed: String?               // the fix made on this screen, for its Undo
    @State private var errorAlert: String?
    @State private var working = false

    var body: some View {
        Group {
            if let info {
                content(info)
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 36)).foregroundStyle(.orange)
                    Text(error).multilineTextAlignment(.center)
                    Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: dav.map { ObjectIdentifier($0) }) { await watch() }
        .overlay { if working { ProgressView().padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .confirmationDialog("Move \(copies) cop\(copies == 1 ? "y" : "ies") to Recently deleted?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Move to Recently deleted") { Task { await apply() } }
        } message: {
            Text("One copy of each file stays where it is. You can undo this, and Recently deleted keeps the copies for 30 days.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorAlert != nil }, set: { if !$0 { errorAlert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorAlert ?? "")
        }
    }

    // MARK: screens

    @ViewBuilder
    private func content(_ d: Duplicates) -> some View {
        if d.folders.isEmpty {
            message("person.crop.circle.badge.questionmark", "No folder of your own",
                    "Duplicates searches only a folder that is yours alone. An administrator can give you one.")
        } else if d.progress.state == "busy" {
            message("hourglass", "The NAS is busy", "It is searching for duplicates for someone else. This screen updates by itself when the NAS is free.")
        } else if d.progress.state == "scanning" {
            searching(d)
        } else if d.progress.state == "fixing" {
            VStack(spacing: 14) {
                ProgressView()
                Text("Moving copies to Recently deleted").font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let id = justFixed, let fix = d.fixes.first(where: { $0.id == id }) {
            done(d, fix)
        } else if let r = d.result, !r.groups.isEmpty {
            results(d, r)
        } else {
            start(d)
        }
    }

    private func message(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// No result yet, or nothing found: what it does, and the button.
    private func start(_ d: Duplicates) -> some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "doc.on.doc").font(.system(size: 40)).foregroundStyle(Color.accentColor)
                    if let r = d.result {
                        Text(r.stopped ? "Search stopped" : "No duplicates in \(d.folderNames)").font(.headline)
                        Text("Searched \(r.files) files on \(Self.date(r.at)).")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("Find duplicates in \(d.folderNames)").font(.headline).multilineTextAlignment(.center)
                        Text("Finds files stored more than once in your folder. Only files with exactly the same contents count.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    Button(d.result == nil ? "Search" : "Search again") { Task { await run("scan") } }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } footer: {
                Text("The NAS does the search, not the phone. Nothing changes until you choose to move copies.")
            }
            earlier(d)
        }
    }

    private func searching(_ d: Duplicates) -> some View {
        let p = d.progress
        let total = p.total ?? 0
        let comparing = total > 0
        let fraction = comparing ? Double(p.done ?? 0) / Double(total) : 0
        return VStack(spacing: 14) {
            ZStack {
                Circle().stroke(Color.accentColor.opacity(0.15), lineWidth: 14)
                if comparing {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(fraction * 100))%").font(.title.bold()).monospacedDigit()
                } else {
                    ProgressView()
                }
            }
            .frame(width: 150, height: 150)
            .padding(.top, 30)
            Text(comparing ? "Comparing files in \(d.folderNames)" : "Listing files in \(d.folderNames)").font(.headline)
            Text(comparing ? "\(p.done ?? 0) of \(total) files" : "\(p.done ?? 0) files")
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Text("The NAS does the search. You can leave this screen or close the app; the result waits here.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 20)
                .padding(.top, 10)
            Button("Stop") { Task { await run("stop") } }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func results(_ d: Duplicates, _ r: Duplicates.Result) -> some View {
        let strip = d.folders.count == 1
        return List {
            Section {
                HStack(spacing: 8) {
                    tile("\(r.groups.count + (r.more ?? 0))", "Duplicate groups")
                    tile("\(copies)", "Extra copies")
                    tile(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), "Space you can free")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("Found \(Self.date(r.at)). Tap a file to keep that one instead.")
            }
            ForEach(r.groups) { g in
                Section {
                    groupHeader(g)
                    ForEach(Array(g.files.enumerated()), id: \.offset) { i, f in
                        fileRow(g, i, f, strip: strip)
                    }
                }
            }
            if let more = r.more, more > 0 {
                Section {
                    Text("\(more) smaller group\(more == 1 ? "" : "s") show after this fix.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Search again") { Task { await run("scan") } }
            }
            earlier(d)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                Button { confirm = true } label: {
                    Text(copies == 0 ? "Nothing to move" : "Move \(copies) cop\(copies == 1 ? "y" : "ies") to Recently deleted")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(copies == 0 || working)
                Text("Nothing changes until you tap it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func groupHeader(_ g: Duplicates.Group) -> some View {
        let on = g.fixable && !skip.contains(g.id)
        return Button {
            if skip.contains(g.id) { skip.remove(g.id) } else { skip.insert(g.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: FolderView.icon(g.files.first?.name ?? "")).foregroundStyle(.secondary).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(g.files[keepIndex(g)].name).foregroundStyle(.primary).lineLimit(1)
                    Text("\(g.files.count) files · \(ByteCountFormatter.string(fromByteCount: g.size, countStyle: .file)) each")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
            }
        }
        .disabled(!g.fixable)
    }

    private func fileRow(_ g: Duplicates.Group, _ i: Int, _ f: Duplicates.File, strip: Bool) -> some View {
        let kept = keepIndex(g) == i
        let goes = !kept && f.writable && !skip.contains(g.id)
        let shown = strip ? f.path.split(separator: "/").dropFirst().joined(separator: "/") : f.path
        return Button {
            keep[g.id] = i
        } label: {
            HStack(spacing: 10) {
                if kept {
                    Text("Keep").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: goes ? "trash.circle.fill" : "minus.circle")
                        .foregroundStyle(goes ? Color.accentColor : Color.secondary)
                }
                Text(shown).font(.footnote).foregroundStyle(.primary).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: 4)
                if !f.writable {
                    Text("Read only · stays").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(kept)
    }

    private func done(_ d: Duplicates, _ fix: Duplicates.Fix) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(fix.undone != nil ? "Undone: the copies are back"
                         : "\(fix.count) cop\(fix.count == 1 ? "y" : "ies") moved to Recently deleted").font(.headline)
                    if fix.undone == nil {
                        Text("\(ByteCountFormatter.string(fromByteCount: fix.bytes, countStyle: .file)) freed. They stay there for 30 days.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if fix.skipped > 0 {
                        Text("\(fix.skipped) cop\(fix.skipped == 1 ? "y was" : "ies were") left alone: changed since the search.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                if fix.undone == nil && fix.count > 0 {
                    Button("Undo") { Task { await undo(fix) } }
                }
            }
            Section {
                Button(d.result?.groups.isEmpty == false ? "Show the other duplicates" : "Search again") {
                    if d.result?.groups.isEmpty == false { justFixed = nil } else { Task { await run("scan") } }
                }
            }
            earlier(d, except: fix.id)
        }
    }

    @ViewBuilder
    private func earlier(_ d: Duplicates, except: String? = nil) -> some View {
        let fixes = d.fixes.filter { $0.id != except && $0.count > 0 }
        if !fixes.isEmpty {
            Section("Earlier fixes") {
                ForEach(fixes) { fx in
                    HStack {
                        Text("\(Self.date(fx.at)) · \(fx.count) cop\(fx.count == 1 ? "y" : "ies")")
                        Spacer()
                        if fx.undone != nil {
                            Text("Undone").foregroundStyle(.secondary)
                        } else {
                            Button("Undo") { Task { await undo(fx) } }
                        }
                    }
                }
            }
        }
    }

    // MARK: choices

    private func keepIndex(_ g: Duplicates.Group) -> Int {
        let k = keep[g.id] ?? g.keep
        return g.files.indices.contains(k) ? k : g.keep
    }

    /// The copies that go with the current choices: every changeable file but the kept one.
    private var chosen: [(group: Duplicates.Group, keep: Int, copies: Int)] {
        var out: [(group: Duplicates.Group, keep: Int, copies: Int)] = []
        for g in info?.result?.groups ?? [] where !skip.contains(g.id) {
            let k = keepIndex(g)
            let n = g.files.indices.filter { $0 != k && g.files[$0].writable }.count
            if n > 0 { out.append((group: g, keep: k, copies: n)) }
        }
        return out
    }

    private var copies: Int { chosen.reduce(0) { $0 + $1.copies } }
    private var bytes: Int64 { chosen.reduce(0) { $0 + $1.group.size * Int64($1.copies) } }

    static func date(_ t: Double) -> String {
        Date(timeIntervalSince1970: t).formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    // MARK: talking to the NAS

    private func load() async {
        guard let dav else { return }
        do {
            let d = try await dav.duplicates()
            if d.result?.id != info?.result?.id { keep = [:]; skip = [] }    // a new search: Talon's suggestions again
            info = d
            error = nil
        } catch {
            if Task.isCancelled { return }
            if DavError.isUnreachable(error), await session.settleRoute() { return }
            if info == nil { self.error = error.localizedDescription }
        }
    }

    /// Loads, then keeps the screen current while the NAS searches or moves copies.
    private func watch() async {
        await load()
        while !Task.isCancelled, info?.progress.running == true {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            await load()
        }
    }

    private func run(_ action: String) async {
        guard let dav else { return }
        do {
            try await dav.duplicates(action)
            justFixed = nil
            await watch()
        } catch {
            errorAlert = error.localizedDescription
        }
    }

    private func apply() async {
        guard let dav, let r = info?.result else { return }
        let choices: [[String: Any]] = chosen.map { ["group": $0.group.id, "keep": $0.keep] }
        guard !choices.isEmpty else { return }
        do {
            try await dav.duplicates("apply", ["scan": r.id, "choices": choices])
            keep = [:]; skip = []                      // the groups change: Talon's suggestions again
            await watch()
            if info?.progress.state == "fixed", let first = info?.fixes.first { justFixed = first.id }
            if info?.progress.state == "error" { errorAlert = info?.progress.error ?? "The copies could not be moved." }
        } catch {
            errorAlert = error.localizedDescription
        }
    }

    private func undo(_ fix: Duplicates.Fix) async {
        guard let dav else { return }
        working = true
        defer { working = false }
        do {
            try await dav.duplicates("undo", ["fix": fix.id])
            await load()
        } catch {
            errorAlert = error.localizedDescription
        }
    }
}
