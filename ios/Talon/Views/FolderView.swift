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
    @State private var items: [DavItem]?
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

    private var folder: some View {
        Group {
            if searching {
                results
            } else if let items {
                if items.isEmpty {
                    empty
                } else {
                    let shown = sorted(items)
                    List {
                        ForEach(shown) { item in row(item) }
                            .onDelete(perform: deleteAction(shown))
                    }
                    .listStyle(.plain)
                }
            } else if let error {
                failure(error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(path.isEmpty ? .large : .inline)
        .searchable(text: $query, prompt: path.isEmpty ? "Search all files" : "Search in \(title)")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task(id: query) { await search() }
        .refreshable { await load() }
        .task { if items == nil { await load() } }
        .toolbar {
            if showsBin {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { help = true } label: { Image(systemName: "questionmark.circle") }
                        .accessibilityLabel("Help")
                }
                ToolbarItem(placement: .navigationBarTrailing) { binButton }
            }
            if inShare {
                ToolbarItem(placement: .navigationBarTrailing) { sortMenu }
                ToolbarItem(placement: .navigationBarTrailing) { addMenu }
            }
        }
        .onAppear { if showsBin { Task { await countBin() } } }
        .sheet(isPresented: $help) { HelpView() }
        .safeAreaInset(edge: .bottom) { VStack(spacing: 0) { undoBar; progressBar } }
        .task(id: undo?.ref) {
            guard undo != nil else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { withAnimation { undo = nil } }
        }
        .overlay { if let opening { busy("Opening \(opening)…") } }
        .quickLookPreview($preview)
        .fullScreenCover(item: $viewer) { v in
            ImageViewer(items: v.items, index: v.start)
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
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { picked in
            guard !picked.isEmpty else { return }
            Task { await upload(photos: picked); photos = [] }
        }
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
        if item.isDir {
            NavigationLink {
                FolderView(path: item.path, title: item.name)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        if let m = item.modified, inShare { Text(m, style: .date).font(.caption).foregroundStyle(.secondary) }
                    }
                } icon: {
                    Image(systemName: path.isEmpty ? Self.topIcon(item.name) : "folder.fill").foregroundStyle(.tint)
                }
            }
        } else {
            Button { Task { await open(item) } } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1).foregroundStyle(.primary)
                        Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    FileThumb(item: item)
                }
            }
            .contextMenu {
                Button { Task { await open(item) } } label: { Label("Open", systemImage: "eye") }
                Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
            }
        }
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
        }
    }

    private func detail(_ item: DavItem) -> String {
        var parts: [String] = []
        if let s = item.size { parts.append(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)) }
        if let m = item.modified { parts.append(m.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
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
        } catch {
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
        if FileThumb.isPicture(item.name) {
            let pictures = sorted(searching ? (found?.items ?? [item]) : (items ?? [item])).filter { FileThumb.isPicture($0.name) }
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
        guard let dav, !name.isEmpty, !name.contains("/") else { return }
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

    private func upload(files: [URL]) async {
        guard let dav else { return }
        uploading = (0, files.count)
        defer { uploading = nil }
        for (i, url) in files.enumerated() {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                try await dav.upload(url, to: path + [url.lastPathComponent], modified: date)
            } catch { show(error); break }
            uploading = (i + 1, files.count)
        }
        await load()
    }

    private func upload(photos picked: [PhotosPickerItem]) async {
        guard let dav else { return }
        uploading = (0, picked.count)
        defer { uploading = nil }
        for (i, p) in picked.enumerated() {
            do {
                guard let data = try await p.loadTransferable(type: Data.self) else { continue }
                let ext = p.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
                let name = "Photo \(stamp)-\(i + 1).\(ext)"
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
                try data.write(to: tmp)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try await dav.upload(tmp, to: path + [name])
            } catch { show(error); break }
            uploading = (i + 1, picked.count)
        }
        await load()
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
