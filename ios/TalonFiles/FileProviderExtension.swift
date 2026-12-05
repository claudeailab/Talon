import FileProvider
import UniformTypeIdentifiers

/// Talon in the Files app: the shared folders on the NAS, over the app's sign-in (the shared
/// keychain). Open, save, replace and delete files and create folders; renaming and moving
/// stay in the Talon app (items are known by their path, which those change).
/// Deleted items go to the NAS's recycle bin, as everywhere in Talon. Nothing on the NAS is
/// replaced unless the user saves a file Files opened, and only when it was not changed on
/// the NAS meanwhile (else the edit is kept next to it as "Name 2.ext").
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let box = ClientBox()
    private let domain: NSFileProviderDomain

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        recheck()
    }

    func invalidate() {
        Task { [box] in await box.reset() }
    }

    /// Files shows what is on the NAS now: the folders seen are listed again (the working
    /// set), at most once a minute when Files uses Talon.
    private func recheck() {
        guard Seen.due() else { return }
        NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet) { _ in }
    }

    // MARK: items

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        recheck()
        return run({ (i: FileItem?, e: Error?) in completionHandler(i, e) }) { [box] () async throws -> FileItem in
            guard let path = FileItem.path(for: identifier) else { throw NSFileProviderError(.noSuchItem) }
            if path.isEmpty { return FileItem(nil) }
            return FileItem(try await Self.lookup(path, try await box.client()))
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        recheck()
        return run({ (r: (URL, FileItem)?, e: Error?) in completionHandler(r?.0, r?.1, e) }) { [box] () async throws -> (URL, FileItem) in
            guard let path = FileItem.path(for: itemIdentifier), !path.isEmpty else { throw NSFileProviderError(.noSuchItem) }
            let c = try await box.client()
            let item = try await Self.lookup(path, c)
            guard !item.isDir else { throw NSFileProviderError(.noSuchItem) }
            let url = try await c.download(item)
            return (url, FileItem(item))
        }
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        run({ (i: FileItem?, e: Error?) in completionHandler(i, [], false, e) }) { [box] () async throws -> FileItem in
            guard let parent = FileItem.path(for: itemTemplate.parentItemIdentifier), !parent.isEmpty else {
                throw CocoaError(.fileWriteNoPermission)          // the list of shared folders itself
            }
            let type = itemTemplate.contentType ?? .data
            // packages (.pages, .rtfd…) are folders on disk: not supported here
            if type.conforms(to: .package) { throw CocoaError(.featureUnsupported) }
            let c = try await box.client()
            let path = parent + [itemTemplate.filename]
            if let there = try await c.list(parent).first(where: { $0.name == itemTemplate.filename }) {
                // never replaced by a new item: Files asks to keep both or replace
                guard options.contains(.mayAlreadyExist), there.isDir == (type == .folder) else {
                    throw NSFileProviderError(.filenameCollision)
                }
                // the same item again (iOS re-importing): when this copy differs from the NAS's,
                // it is kept next to it instead of being taken for it
                if !there.isDir, let url, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                   Int64(size) != there.size {
                    let taken = Set(try await c.list(parent).map(\.name))
                    let copy = parent + [Self.freeName(itemTemplate.filename, taken: taken)]
                    try await c.upload(url, to: copy, modified: itemTemplate.contentModificationDate ?? nil)
                    return FileItem(try await Self.lookup(copy, c))
                }
                return FileItem(there)
            }
            if type == .folder {
                try await c.makeFolder(path)
            } else {
                let file = try url ?? Self.emptyFile()
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { throw CocoaError(.featureUnsupported) }
                try await c.upload(file, to: path, modified: itemTemplate.contentModificationDate ?? nil)
            }
            return FileItem(try await Self.lookup(path, c))
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        run({ (r: (FileItem, Bool)?, e: Error?) in completionHandler(r?.0, [], r?.1 ?? false, e) }) { [box] () async throws -> (FileItem, Bool) in
            guard let path = FileItem.path(for: item.itemIdentifier), path.count > 1 else { throw CocoaError(.fileWriteNoPermission) }
            let c = try await box.client()
            let now = try await Self.lookup(path, c)
            guard changedFields.contains(.contents), let newContents, !now.isDir else {
                // a new name or folder is not taken over here (see above): Files shows the item as it is
                return (FileItem(now), false)
            }
            // the date Files gives, else now (an old date on new contents would hide the change)
            let modified = changedFields.contains(.contentModificationDate) ? (item.contentModificationDate ?? nil) ?? Date() : Date()
            if FileItem(now).itemVersion.contentVersion == version.contentVersion {
                try await c.upload(newContents, to: path, modified: modified)
                return (FileItem(try await Self.lookup(path, c)), false)
            }
            // changed on the NAS since it was opened here: both are kept, the NAS's one stays
            // under its name and Files shows it; the edit goes next to it
            let parent = Array(path.dropLast())
            let taken = Set(try await c.list(parent).map(\.name))
            try await c.upload(newContents, to: parent + [Self.freeName(now.name, taken: taken)], modified: Date())
            return (FileItem(now), true)
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        run({ (_: Void?, e: Error?) in completionHandler(e) }) { [box] () async throws -> Void in
            guard let path = FileItem.path(for: identifier), path.count > 1 else { throw CocoaError(.fileWriteNoPermission) }
            let c = try await box.client()
            let item: DavItem
            do {
                item = try await Self.lookup(path, c)
            } catch let e as NSFileProviderError where e.code == .noSuchItem {
                return                                                  // gone already
            }
            // a file only when it is the version Files knows (not one changed on the NAS since)
            if !item.isDir, FileItem(item).itemVersion.contentVersion != version.contentVersion {
                throw NSFileProviderError(.deletionRejected)
            }
            // a folder only with what is in it when Files asked for that, and only when Files
            // has seen everything in it (not files added on the NAS meanwhile)
            if item.isDir {
                if !options.contains(.recursive), !(try await c.list(path)).isEmpty { throw NSFileProviderError(.directoryNotEmpty) }
                if !(try await Self.allSeen(path, c)) { throw NSFileProviderError(.deletionRejected) }
            }
            try await c.delete(item)                                    // to the recycle bin
            Seen.forget(path)
        }
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        if containerItemIdentifier == .workingSet { return WorkingSet(box: box) }
        guard let path = FileItem.path(for: containerItemIdentifier) else { throw NSFileProviderError(.noSuchItem) }
        return FolderEnumerator(path: path, box: box)
    }

    // MARK: helpers

    /// the item at a path, from its folder's list
    static func lookup(_ path: [String], _ c: DavClient) async throws -> DavItem {
        guard let name = path.last else { throw NSFileProviderError(.noSuchItem) }
        guard let hit = try await c.list(Array(path.dropLast())).first(where: { $0.name == name }) else {
            throw NSFileProviderError(.noSuchItem)
        }
        return hit
    }

    /// Files has seen everything in this folder and the folders in it
    static func allSeen(_ path: [String], _ c: DavClient) async throws -> Bool {
        let inside = try await c.list(path)
        guard Set(inside.map(\.id)).isSubset(of: Seen.ids(path)) else { return false }
        for d in inside where d.isDir {
            if !(try await allSeen(d.path, c)) { return false }
        }
        return true
    }

    /// "Plan.docx" → "Plan 2.docx" (as the app's Keep both)
    static func freeName(_ name: String, taken: Set<String>) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    static func emptyFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url)
        return url
    }

    /// Runs the work and answers once, with the result or an error Files understands.
    private func run<T>(_ done: @escaping (T?, Error?) -> Void, _ work: @escaping () async throws -> T) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let task = Task { [box] in
            do {
                let r = try await work()
                progress.completedUnitCount = 1
                done(r, nil)
            } catch {
                if Self.isConnectionError(error) { await box.reset() }   // a new sign-in or address next time
                done(nil, Self.mapped(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    static func isConnectionError(_ e: Error) -> Bool {
        switch e as? DavError {
        case .http(401, _)?, .unreachable?, .signIn?, .untrusted?: return true
        default: return false
        }
    }

    static func mapped(_ e: Error) -> Error {
        if e is NSFileProviderError || e is CocoaError { return e }
        if e is CancellationError { return CocoaError(.userCancelled) }
        switch e as? DavError {
        case .http(401, _)?: return NSFileProviderError(.notAuthenticated)
        case .http(403, _)?: return CocoaError(.fileWriteNoPermission)
        case .http(404, _)?, .http(409, _)?: return NSFileProviderError(.noSuchItem)
        case .http(412, _)?: return NSFileProviderError(.filenameCollision)
        case .http(413, _)?, .http(507, _)?: return NSFileProviderError(.insufficientQuota)
        case .unreachable?, .signIn?, .untrusted?: return NSFileProviderError(.serverUnreachable)
        default: return e
        }
    }
}

/// One connection for the extension, made from the app's saved sign-in when first needed
/// (once, also when several requests come at the same time).
actor ClientBox {
    private var making: Task<DavClient, Error>?

    func client() async throws -> DavClient {
        if let making { return try await making.value }
        let t = Task<DavClient, Error> {
            guard let c = await SavedAccount.client() else { throw NSFileProviderError(.notAuthenticated) }
            return c
        }
        making = t
        do {
            return try await t.value
        } catch {
            making = nil
            throw error
        }
    }

    func reset() {
        if let old = making { Task { (try? await old.value)?.close() } }
        making = nil
    }
}

/// The folders Files has listed and what was in each (item ids), so that the working set can
/// list them again and tell Files what is new and what is gone. The 50 most recent.
enum Seen {
    private static let lock = NSLock()
    private static let key = "seen.folders"
    private static let orderKey = "seen.order"
    private static let checkKey = "seen.checked"
    static let limit = 50

    static func record(_ folder: [String], _ ids: [String]) {
        lock.lock(); defer { lock.unlock() }
        let d = UserDefaults.standard
        var all = d.dictionary(forKey: key) as? [String: [String]] ?? [:]
        var order = d.stringArray(forKey: orderKey) ?? []
        let f = folder.joined(separator: "/")
        all[f] = ids
        order.removeAll { $0 == f }
        order.insert(f, at: 0)
        for old in order.dropFirst(limit) { all.removeValue(forKey: old) }
        d.set(all, forKey: key)
        d.set(Array(order.prefix(limit)), forKey: orderKey)
    }

    /// the folders, newest first, with what was in them
    static func folders() -> [([String], [String])] {
        lock.lock(); defer { lock.unlock() }
        let d = UserDefaults.standard
        let all = d.dictionary(forKey: key) as? [String: [String]] ?? [:]
        return (d.stringArray(forKey: orderKey) ?? []).compactMap { f in
            all[f].map { (f.isEmpty ? [] : f.components(separatedBy: "/"), $0) }
        }
    }

    static func ids(_ folder: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        return all[folder.joined(separator: "/")] ?? []
    }

    /// a folder and everything below it is gone
    static func forget(_ folder: [String]) {
        lock.lock(); defer { lock.unlock() }
        let d = UserDefaults.standard
        var all = d.dictionary(forKey: key) as? [String: [String]] ?? [:]
        let f = folder.joined(separator: "/")
        let gone = all.keys.filter { $0 == f || $0.hasPrefix(f + "/") }
        for g in gone { all.removeValue(forKey: g) }
        d.set(all, forKey: key)
        d.set((d.stringArray(forKey: orderKey) ?? []).filter { !gone.contains($0) }, forKey: orderKey)
    }

    /// true at most once a minute (the working set is checked then)
    static func due() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let d = UserDefaults.standard
        let last = d.double(forKey: checkKey)
        let now = Date().timeIntervalSince1970
        guard now - last > 60 else { return false }
        d.set(now, forKey: checkKey)
        return true
    }
}

/// A file or folder on the NAS as Files sees it. nil: the top (the shared folders).
final class FileItem: NSObject, NSFileProviderItem {
    let dav: DavItem?

    init(_ dav: DavItem?) { self.dav = dav }

    /// items are known by their path below /dav ("Photos/2026/IMG_1.HEIC")
    static func id(for path: [String]) -> NSFileProviderItemIdentifier {
        path.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(path.joined(separator: "/"))
    }

    static func path(for id: NSFileProviderItemIdentifier) -> [String]? {
        if id == .rootContainer { return [] }
        if id == .trashContainer || id == .workingSet { return nil }
        return id.rawValue.components(separatedBy: "/")
    }

    var itemIdentifier: NSFileProviderItemIdentifier { dav.map { Self.id(for: $0.path) } ?? .rootContainer }
    var parentItemIdentifier: NSFileProviderItemIdentifier { dav.map { Self.id(for: Array($0.path.dropLast())) } ?? .rootContainer }
    var filename: String { dav?.name ?? "Talon" }

    var contentType: UTType {
        guard let d = dav, !d.isDir else { return .folder }
        return UTType(filenameExtension: (d.name as NSString).pathExtension) ?? .data
    }

    var capabilities: NSFileProviderItemCapabilities {
        guard let d = dav else { return [.allowsReading, .allowsContentEnumerating] }       // the shared folders
        if d.path.count == 1 { return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] }   // one shared folder
        if d.isDir { return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsDeleting] }
        return [.allowsReading, .allowsWriting, .allowsDeleting]
    }

    var documentSize: NSNumber? { dav?.isDir == false ? dav?.size.map { NSNumber(value: $0) } : nil }
    var contentModificationDate: Date? { dav?.modified }

    var itemVersion: NSFileProviderItemVersion {
        let v = Data("\(dav?.size ?? 0)-\(dav?.modified?.timeIntervalSince1970 ?? 0)".utf8)
        return NSFileProviderItemVersion(contentVersion: v, metadataVersion: v)
    }
}

/// A new anchor each time: changes are found by listing again, not from a history.
private func freshAnchor() -> NSFileProviderSyncAnchor {
    NSFileProviderSyncAnchor(Data(String(Date().timeIntervalSince1970).utf8))
}

/// The items of one folder, as Files opens it.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator {
    private let path: [String]
    private let box: ClientBox

    init(path: [String], box: ClientBox) {
        self.path = path
        self.box = box
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        Task { [box, path] in
            do {
                let items = try await box.client().list(path)
                Seen.record(path, items.map(\.id))
                observer.didEnumerate(items.map { FileItem($0) })
                observer.finishEnumerating(upTo: nil)
            } catch {
                observer.finishEnumeratingWithError(FileProviderExtension.mapped(error))
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        Task { [box, path] in
            do {
                try await WorkingSet.compare(path, Seen.ids(path), try await box.client(), observer)
                observer.finishEnumeratingChanges(upTo: freshAnchor(), moreComing: false)
            } catch {
                observer.finishEnumeratingWithError(FileProviderExtension.mapped(error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(freshAnchor())
    }
}

/// What changed on the NAS, for Files: the folders it has shown are listed again and
/// compared with what they held (new, changed and deleted files, from the app, the web
/// page or another device).
final class WorkingSet: NSObject, NSFileProviderEnumerator {
    private let box: ClientBox

    init(box: ClientBox) { self.box = box }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        observer.finishEnumerating(upTo: nil)          // filled by the folders Files opens
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        Task { [box] in
            do {
                let c = try await box.client()
                for (folder, before) in Seen.folders() {
                    do {
                        try await Self.compare(folder, before, c, observer)
                    } catch {
                        if FileProviderExtension.isConnectionError(error) || error is CancellationError { throw error }
                        guard Self.isGone(error), !folder.isEmpty else { continue }      // tried again next time
                        // the folder itself is gone
                        observer.didDeleteItems(withIdentifiers: before.map { NSFileProviderItemIdentifier($0) } + [FileItem.id(for: folder)])
                        Seen.forget(folder)
                    }
                }
                observer.finishEnumeratingChanges(upTo: freshAnchor(), moreComing: false)
            } catch {
                observer.finishEnumeratingWithError(FileProviderExtension.mapped(error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(freshAnchor())
    }

    static func isGone(_ e: Error) -> Bool {
        if let e = e as? NSFileProviderError { return e.code == .noSuchItem }
        switch e as? DavError {
        case .http(404, _)?, .http(409, _)?: return true
        default: return false
        }
    }

    /// Lists a folder again and tells Files what is in it now and what is no longer there.
    static func compare(_ folder: [String], _ before: [String], _ c: DavClient, _ observer: NSFileProviderChangeObserver) async throws {
        let items = try await c.list(folder)
        let now = items.map(\.id)
        Seen.record(folder, now)
        if !items.isEmpty { observer.didUpdate(items.map { FileItem($0) }) }
        let gone = Set(before).subtracting(now)
        if !gone.isEmpty {
            observer.didDeleteItems(withIdentifiers: gone.map { NSFileProviderItemIdentifier($0) })
            for g in gone { Seen.forget(g.components(separatedBy: "/")) }
        }
    }
}
