import Photos
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A folder on the NAS: its folders and files. The top level lists the shared folders.
struct FolderView: View {
    let path: [String]
    let title: String
    /// the first screen of the Files tab (also when it opened the only volume or shared folder)
    var isRoot = false
    @Environment(\.dav) private var dav
    @EnvironmentObject private var session: Session
    @State private var items: [DavItem]?
    /// the connection the items were loaded over: a new one (other address) loads them again
    @State private var loadedWith: ObjectIdentifier?
    @State private var error: String?
    @State private var preview: URL?
    @State private var opening: String?
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var importing = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    @State private var uploading: (done: Int, total: Int)?
    @State private var deleting: DavItem?
    @State private var errorAlert: String?
    @State private var query = ""
    @State private var found: (items: [DavItem], more: Bool)?
    @State private var searchError: String?
    /// the last delete, for a few seconds: Undo puts it back
    @State private var undo: (name: String, ref: Deleted.Ref)?
    /// how many items are in Recently deleted (the bin button's badge, on the first screen)
    @State private var binCount = 0
    @State private var help = false
    /// the pictures of this folder, shown full screen (swipe between them, down to close)
    @State private var viewer: Viewer?
    /// sort order, the same in every folder: name, date, size or kind; "natural" is
    /// A to Z for names and kinds, newest first for dates, largest first for sizes
    @AppStorage("sortBy") private var sortBy = "name"
    @AppStorage("sortNatural") private var sortNatural = true
    /// choosing several items (Select): share, save, move or delete them together
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var renaming: DavItem?
    @State private var newName = ""
    @State private var moving: Moving?
    @State private var sharing: SharedFiles?
    @State private var deletingMany: [DavItem]?
    /// uploads with names that are in the folder already: Keep both, Replace or Skip
    @State private var clash: Clash?
    /// something taking a while (preparing files to share, saving, moving)
    @State private var working: String?
    @State private var notice: String?

    private var showsBin: Bool { path.isEmpty || isRoot }

    private var searching: Bool { query.trimmingCharacters(in: .whitespaces).count >= 2 }

    private var inShare: Bool { !path.isEmpty }

    /// the top level holds a single volume or shared folder
    private var onlyOne: DavItem? {
        guard path.isEmpty, let items, items.count == 1, items[0].isDir else { return nil }
        return items[0]
    }

    var body: some View {
        if let only = onlyOne {
            // just one volume or shared folder: open it straight away
            FolderView(path: only.path, title: only.name, isRoot: true)
        } else {
            folder
        }
    }

    private var listing: some View {
        Group {
            if searching {
                results
            } else if let items {
                if items.isEmpty {
                    empty
                } else {
                    let shown = sorted(items)
                    List(selection: $selection) {
                        ForEach(shown) { item in row(item) }
                            .onDelete(perform: selecting ? nil : deleteAction(shown))
                    }
                    .listStyle(.plain)
                    .environment(\.editMode, .constant(selecting ? .active : .inactive))
                }
            } else if let error {
                failure(error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(selecting ? selectTitle : title)
        .navigationBarTitleDisplayMode(path.isEmpty ? .large : .inline)
        // while selecting, the actions take the bottom: the tab bar would cover most of them
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .navigationBarBackButtonHidden(selecting)
        .searchable(text: $query, prompt: path.isEmpty ? "Search all files" : "Search in \(title)")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task(id: query) { await search() }
        .refreshable { await load() }
        .task(id: dav.map { ObjectIdentifier($0) }) {
            let now = dav.map { ObjectIdentifier($0) }
            if items == nil || loadedWith != now { await load() }
        }
        .toolbar { toolbarItems }
    }

    private var navigationLayer: some View {
        listing
        .onAppear { if showsBin { Task { await countBin() } } }
        .sheet(isPresented: $help) { HelpView() }
        .safeAreaInset(edge: .bottom) { VStack(spacing: 0) { undoBar; progressBar } }
        .task(id: undo?.ref) {
            guard undo != nil else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { withAnimation { undo = nil } }
        }
        .overlay { if let opening { busy("Opening \(opening)…") } else if let working { busy(working) } }
    }

    private var actionsLayer: some View {
        navigationLayer
        .sheet(item: $moving) { m in movePicker(m) }
        .sheet(item: $sharing) { s in ShareSheet(urls: s.urls) }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let r = renaming { Task { await rename(r) } } }
            Button("Cancel", role: .cancel) {}
        }
        .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog(deleteManyTitle,
                            isPresented: Binding(get: { deletingMany != nil }, set: { if !$0 { deletingMany = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deletingMany { Task { await delete(many: d) } } }
        } message: {
            Text("You can restore them from Recently deleted for 30 days (when the shared folder's recycle bin is on).")
        }
        .confirmationDialog(clashTitle,
                            isPresented: Binding(get: { clash != nil }, set: { if !$0 { clash = nil } }), titleVisibility: .visible) {
            if let c = clash {
                Button("Keep both") { Task { await c.run(.keepBoth) } }
                Button("Replace", role: .destructive) { Task { await c.run(.replace) } }
                Button("Skip them") { Task { await c.run(.skip) } }
            }
        } message: {
            Text("Keep both adds a number to the new one's name.")
        }
    }

    private var folder: some View {
        actionsLayer
        .quickLookPreview($preview)
        .fullScreenCover(item: $viewer) { v in
            ImageViewer(items: v.items, index: v.start) { item, ref in
                if let ref { undo = (item.name, ref) }
                Task {
                    await load()
                    if showsBin { await countBin() }
                }
            }
                .environment(\.dav, dav)
                .modifier(ClearCover())
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorAlert != nil }, set: { if !$0 { errorAlert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorAlert ?? "")
        }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Name", text: $folderName)
            Button("Create") { Task { await makeFolder() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { Task { await delete(d) } } }
        } message: {
            Text("You can restore it from Recently deleted for 30 days (when the shared folder's recycle bin is on).")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { Task { await upload(files: urls) } }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, matching: .any(of: [.images, .videos]), photoLibrary: .shared())
        .onChange(of: photos) { picked in
            guard !picked.isEmpty else { return }
            Task { await upload(photos: picked); photos = [] }
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        if showsBin && !selecting {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { help = true } label: { Image(systemName: "questionmark.circle") }
                    .accessibilityLabel("Help")
            }
            ToolbarItem(placement: .navigationBarTrailing) { binButton }
        }
        if inShare && selecting {
            ToolbarItem(placement: .navigationBarLeading) {
                let all = Set((items ?? []).map(\.id))
                Button(!all.isEmpty && selection == all ? "Deselect All" : "Select All") {
                    selection = selection == all ? [] : all
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Done") { selecting = false; selection = [] }.fontWeight(.semibold)
            }
            ToolbarItemGroup(placement: .bottomBar) { selectionBar }
        }
        if inShare && !selecting {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { selection = []; selecting = true } label: { Image(systemName: "checkmark.circle") }
                    .disabled(!canSelect)
                    .accessibilityLabel("Select")
            }
            ToolbarItem(placement: .navigationBarTrailing) { sortMenu }
            ToolbarItem(placement: .navigationBarTrailing) { addMenu }
        }
    }

    /// where to move or copy items: a folder inside a shared folder
    private func movePicker(_ m: Moving) -> some View {
        let excluded: Set<[String]> = Set(m.items.filter { $0.isDir }.map { $0.path })
        let title = m.copy ? "Copy to" : "Move to"
        let action = m.copy ? "Copy here" : "Move here"
        return NavigationStack {
            FolderPicker(path: [], title: title, action: action, excluded: excluded) { dest in
                moving = nil
                Task { await transfer(m.items, to: dest, copy: m.copy) }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { moving = nil } } }
        }
        .environment(\.dav, dav)
    }

    private var canSelect: Bool {
        guard let items, !items.isEmpty else { return false }
        return uploading == nil
    }

    private var selectTitle: String {
        selection.isEmpty ? "Select items" : selection.count == 1 ? "1 selected" : "\(selection.count) selected"
    }

    private var deleteManyTitle: String {
        guard let d = deletingMany else { return "" }
        return d.count == 1 ? "Delete 1 item?" : "Delete \(d.count) items?"
    }

    private var clashTitle: String {
        guard let c = clash else { return "" }
        return c.count == 1 ? "1 item with this name is already here" : "\(c.count) items with these names are already here"
    }

    // MARK: toolbar

    /// Recently deleted, with the number of items in it
    private var binButton: some View {
        NavigationLink {
            RecycleView()
        } label: {
            Image(systemName: "trash")
                .overlay(alignment: .topTrailing) {
                    if binCount > 0 {
                        Text(binCount > 99 ? "99+" : String(binCount))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.red, in: Capsule())
                            .offset(x: 10, y: -8)
                    }
                }
        }
        .accessibilityLabel(binCount > 0 ? "Recently deleted, \(binCount) items" : "Recently deleted")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $sortBy) {
                Label("Name", systemImage: "textformat").tag("name")
                Label("Date", systemImage: "calendar").tag("date")
                Label("Size", systemImage: "internaldrive").tag("size")
                Label("Kind", systemImage: "doc.on.doc").tag("kind")
            }
            Picker("Order", selection: $sortNatural) {
                Text(orderNames.natural).tag(true)
                Text(orderNames.reversed).tag(false)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort")
    }

    private var orderNames: (natural: String, reversed: String) {
        switch sortBy {
        case "date": return ("Newest first", "Oldest first")
        case "size": return ("Largest first", "Smallest first")
        default: return ("A to Z", "Z to A")
        }
    }

    /// Folders first, then files in the chosen order (names break ties).
    private func sorted(_ list: [DavItem]) -> [DavItem] {
        func byName(_ a: DavItem, _ b: DavItem) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        func ext(_ i: DavItem) -> String { (i.name as NSString).pathExtension.lowercased() }
        return list.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }
            let before: Bool
            switch sortBy {
            case "date":
                let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
                if x == y { return byName(a, b) }
                before = x > y
            case "size":
                let x = a.size ?? 0, y = b.size ?? 0
                if x == y || a.isDir { return byName(a, b) }
                before = x > y
            case "kind":
                if ext(a) == ext(b) { return byName(a, b) }
                before = ext(a) < ext(b)
            default:
                if a.name.localizedStandardCompare(b.name) == .orderedSame { return false }
                before = byName(a, b)
            }
            return sortNatural ? before : !before
        }
    }

    private var addMenu: some View {
        Menu {
            Button { pickingPhotos = true } label: { Label("Upload photos", systemImage: "photo") }
            Button { importing = true } label: { Label("Upload files", systemImage: "doc") }
            Button { folderName = ""; newFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
        } label: {
            Image(systemName: "plus")
        }
        .disabled(uploading != nil)
    }

    // MARK: rows

    @ViewBuilder
    private var undoBar: some View {
        if let u = undo {
            HStack {
                Text("\u{201C}\(u.name)\u{201D} deleted").lineLimit(1)
                Spacer()
                Button("Undo") { Task { await restore(u.ref) } }.fontWeight(.semibold)
            }
            .font(.subheadline)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .foregroundStyle(.white)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// swipe to delete, inside a shared folder (not on the list of shared folders)
    private func deleteAction(_ items: [DavItem]) -> ((IndexSet) -> Void)? {
        guard inShare else { return nil }
        return { idx in deleting = idx.first.map { items[$0] } }
    }

    @ViewBuilder
    private func row(_ item: DavItem) -> some View {
        if selecting {
            rowLabel(item)                                  // a tap selects it
        } else if item.isDir {
            NavigationLink {
                FolderView(path: item.path, title: item.name)
            } label: {
                rowLabel(item)
            }
            .contextMenu { if inShare { actions(item) } }
        } else {
            Button { Task { await open(item) } } label: { rowLabel(item) }
                .contextMenu {
                    Button { Task { await open(item) } } label: { Label("Open", systemImage: "eye") }
                    actions(item)
                }
        }
    }

    private func rowLabel(_ item: DavItem) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).foregroundStyle(.primary)
                if item.isDir {
                    if let m = item.modified, inShare { Text(m, style: .date).font(.caption).foregroundStyle(.secondary) }
                } else {
                    Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            if item.isDir {
                Image(systemName: path.isEmpty ? Self.topIcon(item.name) : "folder.fill").foregroundStyle(.tint)
            } else {
                FileThumb(item: item)
            }
        }
    }

    /// what can be done with an item inside a shared folder (its context menu)
    @ViewBuilder
    private func actions(_ item: DavItem) -> some View {
        if !item.isDir {
            Button { Task { await share([item]) } } label: { Label("Share", systemImage: "square.and.arrow.up") }
            if FileThumb.isMedia(item.name) {
                Button { Task { await saveToPhotos([item]) } } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
            }
        }
        Button { newName = item.name; renaming = item } label: { Label("Rename", systemImage: "pencil") }
        Button { moving = Moving(items: [item], copy: false) } label: { Label("Move", systemImage: "folder") }
        Button { moving = Moving(items: [item], copy: true) } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
    }

    /// the items ticked in Select
    private var chosen: [DavItem] { (items ?? []).filter { selection.contains($0.id) } }

    @ViewBuilder
    private var selectionBar: some View {
        let list = chosen
        let files = list.filter { !$0.isDir }
        Button { Task { await share(files) } } label: { Image(systemName: "square.and.arrow.up") }
            .disabled(files.isEmpty || files.count != list.count)
            .accessibilityLabel("Share")
        Spacer()
        Button { Task { await saveToPhotos(files) } } label: { Image(systemName: "square.and.arrow.down") }
            .disabled(files.isEmpty || !files.allSatisfy { FileThumb.isMedia($0.name) } || files.count != list.count)
            .accessibilityLabel("Save to Photos")
        Spacer()
        Button { moving = Moving(items: list, copy: false) } label: { Image(systemName: "folder") }
            .disabled(list.isEmpty)
            .accessibilityLabel("Move")
        Spacer()
        Button { moving = Moving(items: list, copy: true) } label: { Image(systemName: "doc.on.doc") }
            .disabled(list.isEmpty)
            .accessibilityLabel("Copy")
        Spacer()
        Button(role: .destructive) { deletingMany = list } label: { Image(systemName: "trash") }
            .disabled(list.isEmpty)
            .accessibilityLabel("Delete")
    }

    /// search results: each with the folder it is in
    @ViewBuilder
    private var results: some View {
        if let found {
            if found.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("No results").font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(found.items) { item in
                        hit(item)
                    }
                    if found.more {
                        Text("Showing the first \(found.items.count). Type more to narrow it down.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
            }
        } else if let searchError {
            failure(searchError)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func hit(_ item: DavItem) -> some View {
        let place = item.path.dropLast().joined(separator: " › ")
        if item.isDir {
            NavigationLink {
                FolderView(path: item.path, title: item.name)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                } icon: {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                }
            }
            // the same actions as in the folder (not on a shared folder itself)
            .contextMenu { if item.path.count > 1 { actions(item) } }
        } else {
            Button { Task { await open(item) } } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1).foregroundStyle(.primary)
                        Text(place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                } icon: {
                    FileThumb(item: item)
                }
            }
            .contextMenu {
                Button { Task { await open(item) } } label: { Label("Open", systemImage: "eye") }
                actions(item)
            }
        }
    }

    private func detail(_ item: DavItem) -> String {
        var parts: [String] = []
        if let s = item.size { parts.append(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)) }
        if let m = item.modified { parts.append(m.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }

    /// why a name typed for a new folder or a rename can't be used, or nil
    static func badName(_ name: String) -> String? {
        if name.contains("/") { return "A name can't contain \u{201C}/\u{201D}." }
        if name == "." || name == ".." { return "This name can't be used." }
        return nil
    }

    /// the top level: a whole volume (administrators) or a shared folder
    static func topIcon(_ name: String) -> String {
        name.hasPrefix("Volume ") ? "internaldrive" : "externaldrive.connected.to.line.below"
    }

    static func icon(_ name: String) -> String {
        let t = UTType(filenameExtension: (name as NSString).pathExtension.lowercased())
        if t?.conforms(to: .image) == true { return "photo" }
        if t?.conforms(to: .movie) == true || t?.conforms(to: .video) == true { return "film" }
        if t?.conforms(to: .audio) == true { return "music.note" }
        if t?.conforms(to: .pdf) == true { return "doc.richtext" }
        if t?.conforms(to: .archive) == true { return "doc.zipper" }
        if t?.conforms(to: .text) == true { return "doc.text" }
        return "doc"
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: path.isEmpty ? "externaldrive" : "folder").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(path.isEmpty ? "No folders yet" : "This folder is empty").font(.headline)
            Text(path.isEmpty ? "Ask an administrator for access." : "Add files with +.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 36)).foregroundStyle(.orange)
            Text(text).multilineTextAlignment(.center)
            Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func busy(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text).font(.subheadline).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var progressBar: some View {
        if let u = uploading {
            VStack(alignment: .leading, spacing: 6) {
                Text("Uploading \(min(u.done + 1, u.total)) of \(u.total)").font(.footnote.weight(.medium))
                ProgressView(value: Double(u.done), total: Double(max(u.total, 1)))
            }
            .padding()
            .background(.regularMaterial)
        }
    }

    // MARK: actions

    private func countBin() async {
        guard let dav, let bin = try? await dav.recycleBin() else { return }
        binCount = bin.items.count
    }

    private func load() async {
        guard let dav else { return }
        do {
            items = try await dav.list(path)
            error = nil
            loadedWith = ObjectIdentifier(dav)
            // after a change made from the search results: they show it too
            if searching { await search() }
        } catch {
            // the address in use did not answer: Talon switches to the NAS's other address and
            // this folder loads again over it (the task above); an error only when neither answers
            if Task.isCancelled { return }      // a newer load runs (the connection changed)
            if DavError.isUnreachable(error), await session.settleRoute() { return }
            if items == nil { self.error = error.localizedDescription }
        }
    }

    /// asks the NAS once typing pauses
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, let dav else { found = nil; searchError = nil; return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        found = nil
        searchError = nil
        do {
            let r = try await dav.search(text, in: path)
            if !Task.isCancelled { found = r }
        } catch {
            if !Task.isCancelled { searchError = error.localizedDescription }
        }
    }

    private func open(_ item: DavItem) async {
        // pictures open in the viewer, with the folder's other pictures a swipe away
        if FileThumb.isMedia(item.name) {
            let pictures = sorted(searching ? (found?.items ?? [item]) : (items ?? [item])).filter { FileThumb.isMedia($0.name) }
            let list = pictures.contains(item) ? pictures : [item]
            viewer = Viewer(items: list, start: list.firstIndex(of: item) ?? 0)
            return
        }
        guard let dav, opening == nil else { return }
        opening = item.name
        defer { opening = nil }
        do { preview = try await dav.download(item) } catch { show(error) }
    }

    private func makeFolder() async {
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dav, !name.isEmpty else { return }
        if let problem = Self.badName(name) { errorAlert = problem; return }
        if (items ?? []).contains(where: { $0.name == name }) {
            errorAlert = "Something with this name is already there."
            return
        }
        do { try await dav.makeFolder(path + [name]); await load() } catch { show(error) }
    }

    private func delete(_ item: DavItem) async {
        guard let dav else { return }
        do {
            let ref = try await dav.delete(item)
            await load()
            if let ref { withAnimation { undo = (item.name, ref) } }
            if showsBin { await countBin() }
        } catch { show(error) }
    }

    private func restore(_ ref: Deleted.Ref) async {
        guard let dav else { return }
        withAnimation { undo = nil }
        do { try await dav.recycle([ref], restore: true); await load() } catch { show(error) }
        if showsBin { await countBin() }
    }

    // MARK: uploads

    /// Picks the name for an upload: its own, or with Keep both "Name 2.ext"; nil to skip it.
    private func target(_ name: String, _ choice: SameName, _ taken: inout Set<String>) -> String? {
        if !taken.contains(name) { taken.insert(name); return name }
        switch choice {
        case .skip: return nil
        case .replace: return name
        case .keepBoth:
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            var n = 2
            var candidate = name
            repeat {
                candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                n += 1
            } while taken.contains(candidate)
            taken.insert(candidate)
            return candidate
        }
    }

    /// Uploads after asking what to do with names that are in the folder already.
    private func upload(names: [String?], run: @escaping (SameName) async -> Void) async {
        await load()
        let here = Set((items ?? []).map(\.name))
        let same = names.compactMap { $0 }.filter { here.contains($0) }.count
        if same > 0 {
            clash = Clash(count: same, run: run)
        } else {
            await run(.keepBoth)
        }
    }

    private func upload(files: [URL]) async {
        await upload(names: files.map(\.lastPathComponent)) { choice in await send(files: files, choice) }
    }

    private func send(files: [URL], _ choice: SameName) async {
        guard let dav else { return }
        var taken = Set((items ?? []).map(\.name))
        uploading = (0, files.count)
        defer { uploading = nil }
        for (i, url) in files.enumerated() {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let name = target(url.lastPathComponent, choice, &taken) {
                do {
                    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    try await dav.upload(url, to: path + [name], modified: date)
                } catch { show(error); break }
            }
            uploading = (i + 1, files.count)
        }
        await load()
    }

    /// A photo or video chosen in the picker: from the library with its original name and
    /// date when Talon may read the photos, else the copy the picker gives.
    private struct Picked {
        let item: PhotosPickerItem
        let resource: PHAssetResource?
        let date: Date?
        var name: String? { resource?.originalFilename }
    }

    private func upload(photos picked: [PhotosPickerItem]) async {
        let library = PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading
        let list: [Picked] = picked.map { p in
            if library, let id = p.itemIdentifier,
               let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
               let r = PhotoBackup.original(asset) {
                return Picked(item: p, resource: r, date: asset.creationDate)
            }
            return Picked(item: p, resource: nil, date: nil)
        }
        await upload(names: list.map(\.name)) { choice in await send(photos: list, choice) }
    }

    private func send(photos list: [Picked], _ choice: SameName) async {
        guard let dav else { return }
        var taken = Set((items ?? []).map(\.name))
        uploading = (0, list.count)
        defer { uploading = nil }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
        for (i, p) in list.enumerated() {
            do {
                var file: URL?
                var name: String
                var picked: PickedFile?
                if p.resource == nil { picked = try? await p.item.loadTransferable(type: PickedFile.self) }
                if let r = p.resource {
                    name = r.originalFilename
                    if let n = target(name, choice, &taken) {
                        name = n
                        file = try await PhotoBackup.export(r, name: n, keep: false)
                    }
                } else if let picked {
                    // the picker's copy, streamed from its file
                    let own = picked.url.lastPathComponent
                    let ext = picked.url.pathExtension
                    name = ext.isEmpty || own.count > 60 ? "Photo \(stamp)-\(i + 1)\(ext.isEmpty ? "" : "." + ext)" : own
                    if let n = target(name, choice, &taken) {
                        name = n
                        file = picked.url
                    } else {
                        try? FileManager.default.removeItem(at: picked.url.deletingLastPathComponent())
                    }
                } else {
                    let loaded = try await p.item.loadTransferable(type: Data.self)
                    guard let data = loaded else { continue }
                    let ext = p.item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    name = "Photo \(stamp)-\(i + 1).\(ext)"
                    if let n = target(name, choice, &taken) {
                        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let tmp = dir.appendingPathComponent(n)
                        try data.write(to: tmp)
                        name = n
                        file = tmp
                    }
                }
                if let file {
                    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    try await dav.upload(file, to: path + [name], modified: p.date)
                }
            } catch { show(error); break }
            uploading = (i + 1, list.count)
        }
        await load()
    }

    // MARK: file actions

    private func rename(_ item: DavItem) async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dav, !name.isEmpty, name != item.name else { return }
        if let problem = Self.badName(name) { errorAlert = problem; return }
        do {
            try await dav.move(item, to: Array(item.path.dropLast()) + [name])
            await load()
        } catch { show(error) }
    }

    /// Moves or copies items into a folder; ones whose name is taken there are left as they are.
    private func transfer(_ list: [DavItem], to dest: [String], copy: Bool) async {
        guard let dav else { return }
        working = copy ? "Copying…" : "Moving…"
        defer { working = nil }
        var taken: [String] = []
        for item in list {
            let parent = Array(item.path.dropLast())
            if parent == dest && !copy { continue }          // already there
            var name = item.name
            if parent == dest {
                // a copy in the same folder: "Name 2.ext"
                var names = Set((items ?? []).map(\.name))
                name = target(item.name, .keepBoth, &names) ?? item.name
            }
            do {
                try await dav.move(item, to: dest + [name], copy: copy)
            } catch DavError.http(412, _) {
                taken.append(item.name)
            } catch {
                show(error)
                break
            }
        }
        selecting = false
        selection = []
        await load()
        if !taken.isEmpty {
            notice = taken.count == 1
                ? "\u{201C}\(taken[0])\u{201D} was not \(copy ? "copied" : "moved"): something with this name is already there."
                : "\(taken.count) items were not \(copy ? "copied" : "moved"): something with their names is already there."
        }
    }

    private func delete(many list: [DavItem]) async {
        guard let dav else { return }
        working = "Deleting…"
        defer { working = nil }
        for item in list {
            do { try await dav.delete(item) } catch { show(error); break }
        }
        selecting = false
        selection = []
        await load()
        if showsBin { await countBin() }
    }

    /// Downloads files and offers them to other apps.
    private func share(_ list: [DavItem]) async {
        guard let dav, !list.isEmpty else { return }
        working = list.count == 1 ? "Preparing \(list[0].name)…" : "Preparing \(list.count) files…"
        defer { working = nil }
        var urls: [URL] = []
        for item in list {
            do { urls.append(try await dav.download(item)) } catch { show(error); return }
        }
        sharing = SharedFiles(urls: urls)
    }

    /// Saves pictures and videos into the iPhone's photo library.
    private func saveToPhotos(_ list: [DavItem]) async {
        guard let dav, !list.isEmpty else { return }
        guard await PhotoSaver.allowed() else {
            errorAlert = PhotoSaver.refused
            return
        }
        working = list.count == 1 ? "Saving \(list[0].name)…" : "Saving \(list.count) items…"
        defer { working = nil }
        var saved = 0
        for item in list {
            do {
                let file = try await dav.download(item)
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try await PhotoSaver.save(item, file: file)
                saved += 1
            } catch {
                show(error)
                break
            }
        }
        selecting = false
        selection = []
        if saved > 0 { notice = saved == 1 ? "Saved to Photos." : "\(saved) items saved to Photos." }
    }

    private func show(_ error: Error) {
        errorAlert = error.localizedDescription
    }
}

/// A file's icon; for a picture its preview from the NAS once it has loaded.
struct FileThumb: View {
    let item: DavItem
    @Environment(\.dav) private var dav
    @State private var image: UIImage?

    private static let pictures: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff"]
    static func isPicture(_ name: String) -> Bool { pictures.contains((name as NSString).pathExtension.lowercased()) }
    /// videos the iPhone plays (shown in the viewer, streamed from the NAS)
    private static let videos: Set<String> = ["mov", "mp4", "m4v"]
    static func isVideo(_ name: String) -> Bool { videos.contains((name as NSString).pathExtension.lowercased()) }
    /// pictures and videos: shown in the viewer
    static func isMedia(_ name: String) -> Bool { isPicture(name) || isVideo(name) }
    private var isPicture: Bool { Self.isPicture(item.name) }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: FolderView.icon(item.name)).foregroundStyle(.secondary)
            }
        }
        .task(id: item.id) {
            if isPicture, image == nil { image = await dav?.thumbnail(item) }
        }
    }
}

/// The pictures shown full screen and the one tapped.
struct Viewer: Identifiable {
    let id = UUID()
    let items: [DavItem]
    let start: Int
}

/// A see-through full-screen cover (iOS 16.4 and later), so the folder shows behind a
/// picture while it is swiped down.
struct ClearCover: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationBackground(.clear)
        } else {
            content
        }
    }
}

/// What to do with an upload whose name is in the folder already.
enum SameName { case keepBoth, replace, skip }

/// Uploads waiting for the answer to "already here".
struct Clash {
    let count: Int
    let run: (SameName) async -> Void
}

/// Items to move or copy, and which of the two.
struct Moving: Identifiable {
    let id = UUID()
    let items: [DavItem]
    let copy: Bool
}

/// Downloaded files for the share sheet.
struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The iPhone's share sheet (AirDrop, Messages, Save to Files…).
struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A photo or video from the picker as a file (not loaded into memory).
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in try copy(received.file) }
        FileRepresentation(importedContentType: .image) { received in try copy(received.file) }
    }

    /// The picker's file is only there during the import: a copy in a folder of its own.
    private static func copy(_ file: URL) throws -> PickedFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        return PickedFile(url: dest)
    }
}

/// Saving pictures and videos from the NAS into the iPhone's photo library.
enum PhotoSaver {
    static let refused = "Talon may not add to your photos. Allow it under Settings \u{2192} Talon \u{2192} Photos."

    /// asks the first time; true when Talon may add photos
    static func allowed() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        return status == .authorized || status == .limited
    }

    /// adds a downloaded file, with its name and date
    static func save(_ item: DavItem, file: URL) async throws {
        let video = FileThumb.isVideo(item.name)
        let name = item.name
        let date = item.modified
        try await PHPhotoLibrary.shared().performChanges {
            let r = PHAssetCreationRequest.forAsset()
            let o = PHAssetResourceCreationOptions()
            o.originalFilename = name
            r.addResource(with: video ? .video : .photo, fileURL: file, options: o)
            if let date { r.creationDate = date }
        }
    }
}
