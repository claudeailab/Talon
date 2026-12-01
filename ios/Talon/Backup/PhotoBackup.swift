import Foundation
import Photos
import UIKit

/// Backs up the camera roll to a folder on the NAS: <folder>/<year>/<year-month>/<original file name>,
/// the original files (HEIC, JPEG, MOV…) with their original dates. Photos already on
/// the NAS are remembered, so each one is uploaded once.
@MainActor
final class PhotoBackup: ObservableObject {
    static let shared = PhotoBackup()

    enum State: Equatable { case idle, preparing, running, done, failed(String) }

    @Published var state: State = .idle
    @Published var done = 0
    @Published var total = 0
    @Published var current = ""
    @Published private(set) var backedUp = 0
    @Published private(set) var inLibrary = 0

    /// the folder on the NAS, e.g. ["Photos", "iPhone"]
    @Published var folder: [String] = UserDefaults.standard.stringArray(forKey: "backup.folder") ?? [] {
        didSet { UserDefaults.standard.set(folder, forKey: "backup.folder"); Task { await refreshCounts() } }
    }
    @Published var pictures: Bool = UserDefaults.standard.object(forKey: "backup.pictures") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pictures, forKey: "backup.pictures"); Task { await refreshCounts() } }
    }
    @Published var videos: Bool = UserDefaults.standard.object(forKey: "backup.videos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(videos, forKey: "backup.videos"); Task { await refreshCounts() } }
    }
    @Published var automatic: Bool = UserDefaults.standard.bool(forKey: "backup.auto") {
        didSet { UserDefaults.standard.set(automatic, forKey: "backup.auto") }
    }
    @Published private(set) var lastRun: Date? = UserDefaults.standard.object(forKey: "backup.last") as? Date
    /// photos handed to iOS that it is still uploading in the background
    @Published private(set) var waiting = 0

    private var task: Task<Void, Never>?
    private var uploaded: Set<String> = []
    private var storeKey = ""
    private var account: Account?

    var running: Bool { state == .preparing || state == .running }

    // MARK: what was uploaded, per NAS and folder

    private func storeURL(_ key: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = key.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return dir.appendingPathComponent("backup-\(String(safe)).json")
    }

    private func key(_ account: Account) -> String {
        "\(account.server.absoluteString)|\(account.user)|\(folder.joined(separator: "/"))"
    }

    private func load(_ account: Account) {
        let key = key(account)
        guard key != storeKey else { return }
        storeKey = key
        if let data = try? Data(contentsOf: storeURL(key)), let ids = try? JSONDecoder().decode([String].self, from: data) {
            uploaded = Set(ids)
        } else {
            uploaded = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Array(uploaded)) { try? data.write(to: storeURL(storeKey), options: .atomic) }
    }

    // MARK: counts

    private func assets() -> [PHAsset] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        // the kinds chosen under Settings (Backup Pictures, Backup Videos)
        let kinds = (pictures ? [PHAssetMediaType.image] : []) + (videos ? [PHAssetMediaType.video] : [])
        if kinds.isEmpty { return [] }
        opts.predicate = NSPredicate(format: "mediaType IN %@", kinds.map { NSNumber(value: $0.rawValue) })
        let r = PHAsset.fetchAssets(with: opts)
        var out: [PHAsset] = []
        out.reserveCapacity(r.count)
        r.enumerateObjects { a, _, _ in out.append(a) }
        return out
    }

    func refreshCounts(_ account: Account? = nil) async {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading else { return }
        if let a = account ?? self.account {
            self.account = a
            load(a)
        }
        let all = assets()
        inLibrary = all.count
        backedUp = all.filter { uploaded.contains($0.localIdentifier) }.count
        waiting = await BackgroundUploader.shared.pendingAssets().count
    }

    /// A background upload finished (BackgroundUploader): the photo is on the NAS.
    func markUploaded(_ id: String, store: String) {
        if store == storeKey {
            if uploaded.insert(id).inserted { backedUp += 1 }
            waiting = max(0, waiting - 1)
            save()
            return
        }
        var ids = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: storeURL(store)))) ?? [])
        ids.insert(id)
        if let data = try? JSONEncoder().encode(Array(ids)) { try? data.write(to: storeURL(store), options: .atomic) }
    }

    static func authorize() async -> Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s.allowsReading { return true }
        if s != .notDetermined { return false }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite).allowsReading
    }

    // MARK: running

    func start(_ client: DavClient) {
        guard !running, !folder.isEmpty, Pro.shared.active else { return }
        task = Task { await run(client) }
    }

    func stop() {
        task?.cancel()
    }

    private func run(_ client: DavClient) async {
        state = .preparing
        done = 0
        current = ""
        guard await Self.authorize() else {
            state = .failed("Talon may not read your photos. Allow it under Settings → Privacy & Security → Photos.")
            return
        }
        account = client.account
        load(client.account)
        // the folder is there, and the NAS's date format is known
        do { _ = try await client.list(folder) } catch {
            state = .failed(error.localizedDescription)
            return
        }
        let format = client.dateFormat
        let pending = await BackgroundUploader.shared.pendingAssets()
        let todo = assets().filter { !uploaded.contains($0.localIdentifier) && !pending.contains($0.localIdentifier) }
        total = todo.count
        state = .running
        // keep going for a while when the app goes to the background, and keep the screen on
        UIApplication.shared.isIdleTimerDisabled = true
        var bg = UIApplication.shared.beginBackgroundTask(withName: "Photo backup") {}
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.endBackgroundTask(bg)
            bg = .invalid
        }
        var made = Set<String>()
        do {
            for asset in todo {
                try Task.checkCancellation()
                if let job = try await prepare(asset, client, format, &made, keep: false) {
                    defer { try? FileManager.default.removeItem(at: job.file.deletingLastPathComponent()) }
                    try await client.upload(job.file, to: job.path, modified: job.date)
                }
                uploaded.insert(asset.localIdentifier)
                done += 1
                backedUp += 1
                if done % 10 == 0 { save() }
            }
            save()
            lastRun = Date()
            UserDefaults.standard.set(lastRun, forKey: "backup.last")
            state = .done
        } catch is CancellationError {
            save()
            state = .idle
        } catch {
            save()
            state = (error as? URLError)?.code == .cancelled ? .idle : .failed(error.localizedDescription)
        }
        current = ""
    }

    // MARK: without opening the app

    /// Finds new photos and hands them to iOS, which uploads them even after the app is
    /// closed. Called by iOS in the background (at night, while charging) and by the
    /// Shortcuts action "Back up photos"; stops at the deadline. Returns how many were queued.
    func queueNewPhotos(until deadline: Date, force: Bool = false) async -> Int {
        guard force || automatic, !folder.isEmpty, !running, Pro.shared.active,
              PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading,
              let client = SavedAccount.client() else { return 0 }
        account = client.account
        load(client.account)
        do { _ = try await client.list(folder) } catch { return 0 }
        let format = client.dateFormat
        let pending = await BackgroundUploader.shared.pendingAssets()
        let todo = assets().filter { !uploaded.contains($0.localIdentifier) && !pending.contains($0.localIdentifier) }
        var made = Set<String>()
        var queued = 0
        for asset in todo {
            if Date() > deadline || Task.isCancelled || queued >= 500 { break }
            do {
                guard let job = try await prepare(asset, client, format, &made, keep: true) else { continue }
                BackgroundUploader.shared.enqueue(job.file, request: client.uploadRequest(job.path, modified: job.date),
                                                  asset: asset.localIdentifier, store: storeKey)
                queued += 1
            } catch {
                break
            }
        }
        save()
        current = ""
        waiting = pending.count + queued
        if queued > 0 {
            lastRun = Date()
            UserDefaults.standard.set(lastRun, forKey: "backup.last")
        }
        return queued
    }

    private struct Job { let file: URL; let path: [String]; let date: Date }

    /// Makes the photo's folders and copies it out of the library. nil when the NAS has it
    /// already (it then counts as backed up), else the file and where it goes.
    private func prepare(_ asset: PHAsset, _ client: DavClient, _ format: String, _ made: inout Set<String>,
                         keep: Bool) async throws -> Job? {
        guard let resource = Self.original(asset) else {
            uploaded.insert(asset.localIdentifier)
            return nil
        }
        let date = asset.creationDate ?? Date()
        let year = String(Calendar.current.component(.year, from: date))
        let dir = folder + [year, Self.monthFolder(date, format: format)]
        for i in folder.count..<dir.count {
            let p = Array(dir[0...i])
            let key = p.joined(separator: "/")
            if !made.contains(key) { try await client.makeFolder(p); made.insert(key) }
        }
        current = resource.originalFilename
        let file = try await Self.export(resource, keep: keep)
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
        let name = resource.originalFilename
        var target = dir + [name]
        if let there = try await client.size(of: target) {
            // the same photo is there already, or a different one with the same name
            // (another phone, a reset counter): that one gets the photo's own tag
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            let tag = String(asset.localIdentifier.prefix(8))
            let other = dir + [ext.isEmpty ? "\(base)-\(tag)" : "\(base)-\(tag).\(ext)"]
            var same = there == size
            if !same { same = try await client.size(of: other) == size }
            if same {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                uploaded.insert(asset.localIdentifier)
                return nil
            }
            target = other
        }
        return Job(file: file, path: target, date: date)
    }

    /// The month's folder, written like Settings → Date format on the NAS without the day:
    /// dd-mm-yyyy → 11-2026, dd.mm.yyyy → 11.2026, yyyy-mm-dd → 2026-11 ("/" becomes "-").
    static func monthFolder(_ date: Date, format: String) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        let y = String(format: "%04d", c.year ?? 0)
        let m = String(format: "%02d", c.month ?? 0)
        switch format {
        case "yyyy-mm-dd": return "\(y)-\(m)"
        case "dd.mm.yyyy": return "\(m).\(y)"
        default: return "\(m)-\(y)"
        }
    }

    /// The original photo or video (not an edited version, not the video half of a Live Photo).
    private static func original(_ asset: PHAsset) -> PHAssetResource? {
        let r = PHAssetResource.assetResources(for: asset)
        let want: [PHAssetResourceType] = asset.mediaType == .video ? [.video, .fullSizeVideo] : [.photo, .fullSizePhoto]
        for t in want { if let x = r.first(where: { $0.type == t }) { return x } }
        return r.first
    }

    /// Copies the file out of the photo library (downloading it from iCloud when needed).
    /// keep: for a background upload, in a folder iOS does not clean up meanwhile.
    private static func export(_ resource: PHAssetResource, keep: Bool) async throws -> URL {
        let base = keep
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("uploads", isDirectory: true)
            : FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(resource.originalFilename)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: opts) { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
        return url
    }
}

extension PHAuthorizationStatus {
    var allowsReading: Bool { self == .authorized || self == .limited }
}
