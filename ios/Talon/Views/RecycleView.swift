import SwiftUI

/// Recently deleted: what this user deleted (an administrator: everything) that is still in a
/// shared folder's recycle bin. Restore puts it back where it was; Delete removes it for good.
struct RecycleView: View {
    @Environment(\.dav) private var dav
    @EnvironmentObject private var session: Session
    @State private var bin: DavClient.RecycleBin?
    @State private var error: String?
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var picked: Deleted?
    /// asked first: deleting for good can't be undone
    @State private var forGood: [Deleted]?
    @State private var working = false
    @State private var errorAlert: String?

    var body: some View {
        Group {
            if let bin {
                if bin.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "trash").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Nothing here").font(.headline)
                        Text("Files you delete are kept here for \(bin.keepDays) days.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list(bin)
                }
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
        .navigationTitle("Recently deleted")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, $editMode)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if bin?.items.isEmpty == false {
                    Button(editMode.isEditing ? "Done" : "Select") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        selection = []
                    }
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if editMode.isEditing {
                    Button("Restore") { Task { await change(chosen, restore: true) } }
                        .disabled(selection.isEmpty || working)
                    Spacer()
                    Button("Delete", role: .destructive) { forGood = chosen }
                        .disabled(selection.isEmpty || working)
                }
            }
        }
        .refreshable { await load() }
        .task(id: dav.map { ObjectIdentifier($0) }) { await load() }
        .overlay { if working { ProgressView().padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .confirmationDialog(picked?.name ?? "", isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }), titleVisibility: .visible) {
            if let p = picked {
                Button("Restore") { Task { await change([p], restore: true) } }
                Button("Delete now", role: .destructive) { Task { await change([p], restore: false) } }
            }
        } message: {
            if let p = picked { Text("Restore puts it back in \(Self.place(p)). Delete now removes it for good.") }
        }
        .confirmationDialog(forGoodTitle, isPresented: Binding(get: { forGood != nil }, set: { if !$0 { forGood = nil } }), titleVisibility: .visible) {
            Button("Delete for good", role: .destructive) { if let f = forGood { Task { await change(f, restore: false) } } }
        } message: {
            Text("This cannot be undone.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorAlert != nil }, set: { if !$0 { errorAlert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorAlert ?? "")
        }
    }

    private func list(_ bin: DavClient.RecycleBin) -> some View {
        List(selection: $selection) {
            Text("Items are deleted for good after \(bin.keepDays) days.")
                .font(.footnote).foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
            ForEach(Self.groups(bin.items)) { group in
                Section(group.title) {
                    ForEach(group.items, id: \.key) { item in
                        row(item, keep: bin.keepDays)
                            .tag(item.key)
                            .contentShape(Rectangle())
                            .onTapGesture { if !editMode.isEditing { picked = item } }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { forGood = [item] } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button { Task { await change([item], restore: true) } } label: {
                                    Label("Restore", systemImage: "arrow.uturn.backward")
                                }
                                .tint(.accentColor)
                            }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func row(_ item: Deleted, keep: Int) -> some View {
        let left = max(1, keep - Int(Date().timeIntervalSince(item.date) / 86400))
        var detail = Self.place(item)
        if let me = dav?.account.user, item.by != me { detail += " · by \(item.by)" }
        detail += " · " + ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        return HStack(spacing: 12) {
            Image(systemName: FolderView.icon(item.name)).foregroundStyle(.secondary).frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(left == 1 ? "1 day" : "\(left) days")
                .font(.caption.weight(.medium))
                .foregroundStyle(left <= 3 ? Color.red : Color.orange)
        }
    }

    private var forGoodTitle: String {
        guard let f = forGood else { return "" }
        return f.count == 1 ? "Delete \u{201C}\(f[0].name)\u{201D} for good?" : "Delete \(f.count) items for good?"
    }

    private var chosen: [Deleted] { (bin?.items ?? []).filter { selection.contains($0.key) } }

    static func place(_ item: Deleted) -> String {
        item.wasIn.isEmpty ? "the top of the volume" : item.wasIn.joined(separator: " › ")
    }

    struct DayGroup: Identifiable {
        let title: String
        let items: [Deleted]
        var id: String { title }
    }

    /// Today, Yesterday, This week, Earlier
    static func groups(_ items: [Deleted]) -> [DayGroup] {
        let cal = Calendar.current
        let week = cal.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let titled = items.map { i -> (String, Deleted) in
            if cal.isDateInToday(i.date) { return ("Today", i) }
            if cal.isDateInYesterday(i.date) { return ("Yesterday", i) }
            return (i.date > week ? "This week" : "Earlier", i)
        }
        return ["Today", "Yesterday", "This week", "Earlier"].compactMap { t in
            let g = titled.filter { $0.0 == t }.map { $0.1 }
            return g.isEmpty ? nil : DayGroup(title: t, items: g)
        }
    }

    private func load() async {
        guard let dav else { return }
        do {
            bin = try await dav.recycleBin()
            error = nil
        } catch {
            if Task.isCancelled { return }      // a newer load runs (the connection changed)
            if DavError.isUnreachable(error), await session.settleRoute() { return }   // loads again over the other address
            if bin == nil { self.error = error.localizedDescription }
        }
    }

    private func change(_ items: [Deleted], restore: Bool) async {
        guard let dav, !items.isEmpty else { return }
        working = true
        defer { working = false }
        do {
            try await dav.recycle(items.map(\.ref), restore: restore)
            selection = []
            editMode = .inactive
            await load()
        } catch {
            errorAlert = error.localizedDescription
        }
    }
}
