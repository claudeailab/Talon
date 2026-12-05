import FileProvider
import UniformTypeIdentifiers

/// Talon in the Files app: the shared folders on the NAS, over the app's sign-in (the shared
/// keychain). Open, save, replace and delete files and create folders; renaming and moving
/// stay in the Talon app (items are known by their path, which those change).
/// Deleted items go to the NAS's recycle bin, as everywhere in Talon.
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let box = ClientBox()

    required init(domain: NSFileProviderDomain) {
        super.init()
    }

    func invalidate() {
        Task { await box.reset() }
    }

    // MARK: items

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        run({ (i: FileItem?, e: Error?) in completionHandler(i, e) }) { [box] () async throws -> FileItem in
            guard let path = FileItem.path(for: identifier) else { throw NSFileProviderError(.noSuchItem) }
            if path.isEmpty { return FileItem(nil) }
            return FileItem(try await Self.lookup(path, try await box.client()))
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        run({ (r: (URL, FileItem)?, e: Error?) in completionHandler(r?.0, r?.1, e) }) { [box] () async throws -> (URL, FileItem) in
            guard let path = FileItem.path(for: itemIdentifier), !path.isEmpty else { throw NSFileProviderError(.noSuchItem) }
            let c = try await box.client()
            let item = try await Self.lookup(path, c)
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
            let c = try await box.client()
            let path = parent + [itemTemplate.filename]
            let there = try await c.list(parent).first { $0.name.lowercased() == itemTemplate.filename.lowercased() }
            if let there {
                // never replaced by a new item: Files asks to keep both or replace
                guard options.contains(.mayAlreadyExist) else { throw NSFileProviderError(.filenameCollision) }
                return FileItem(there)
            }
            if itemTemplate.contentType ?? .data == .folder {
                try await c.makeFolder(path)
            } else {
                let file = try url ?? Self.emptyFile()
                try await c.upload(file, to: path, modified: itemTemplate.contentModificationDate ?? nil)
            }
            return FileItem(try await Self.lookup(path, c))
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields, contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        run({ (i: FileItem?, e: Error?) in completionHandler(i, [], false, e) }) { [box] () async throws -> FileItem in
            guard let path = FileItem.path(for: item.itemIdentifier), path.count > 1 else { throw CocoaError(.fileWriteNoPermission) }
            let c = try await box.client()
            if changedFields.contains(.contents), let newContents {
                try await c.upload(newContents, to: path, modified: item.contentModificationDate ?? nil)
            }
            // a new name or folder is not taken over here (see above): Files shows the item as it is
            return FileItem(try await Self.lookup(path, c))
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        run({ (_: Void?, e: Error?) in completionHandler(e) }) { [box] () async throws -> Void in
            guard let path = FileItem.path(for: identifier), path.count > 1 else { throw CocoaError(.fileWriteNoPermission) }
            let c = try await box.client()
            do {
                try await c.delete(try await Self.lookup(path, c))      // to the recycle bin
            } catch let e as NSFileProviderError where e.code == .noSuchItem {
                // gone already
            }
        }
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        FolderEnumerator(path: FileItem.path(for: containerItemIdentifier), box: box)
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

/// One connection for the extension, made from the app's saved sign-in when first needed.
actor ClientBox {
    private var client: DavClient?

    func client() async throws -> DavClient {
        if let client { return client }
        guard let c = await SavedAccount.client() else { throw NSFileProviderError(.notAuthenticated) }
        client = c
        return c
    }

    func reset() {
        client?.close()
        client = nil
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
        return id.rawValue.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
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

/// The items of one folder. Changes on the NAS are found by listing the folder again and
/// comparing with the list seen before.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator {
    private let path: [String]?
    private let box: ClientBox

    init(path: [String]?, box: ClientBox) {
        self.path = path
        self.box = box
    }

    func invalidate() {}

    private var key: String { "seen." + (path?.joined(separator: "/") ?? "") }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        guard let path else { observer.finishEnumerating(upTo: nil); return }
        Task { [box, key] in
            do {
                let items = try await box.client().list(path)
                UserDefaults.standard.set(items.map(\.id), forKey: key)
                observer.didEnumerate(items.map { FileItem($0) })
                observer.finishEnumerating(upTo: nil)
            } catch {
                observer.finishEnumeratingWithError(FileProviderExtension.mapped(error))
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        guard let path else { observer.finishEnumeratingChanges(upTo: anchor, moreComing: false); return }
        Task { [box, key] in
            do {
                let items = try await box.client().list(path)
                let before = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
                let now = Set(items.map(\.id))
                UserDefaults.standard.set(Array(now), forKey: key)
                observer.didUpdate(items.map { FileItem($0) })
                let gone = before.subtracting(now).map { NSFileProviderItemIdentifier($0) }
                if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone) }
                observer.finishEnumeratingChanges(upTo: Self.anchor(), moreComing: false)
            } catch {
                observer.finishEnumeratingWithError(FileProviderExtension.mapped(error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(Self.anchor())
    }

    static func anchor() -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(Data(String(Date().timeIntervalSince1970).utf8))
    }
}
