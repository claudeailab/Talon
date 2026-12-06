import BackgroundTasks
import Foundation
import Photos
import UIKit

/// Backs up the camera roll to a folder on the NAS: <folder>/<year>/<year-month>/<original file name>,
/// the original files (HEIC, JPEG, MOV…) with their original dates. Photos already on
/// the NAS are remembered, so each one is uploaded once. Optionally also the moving part of
/// Live Photos (IMG_0001.MOV next to IMG_0001.HEIC) and edited versions (IMG_E0001.HEIC).
@MainActor
final class PhotoBackup: ObservableObject {
    static let shared = PhotoBackup()

    enum State: Equatable { case idle, preparing, running, done, failed(String) }

    /// Why backups can't run until the user does something: shown on the Photos tab and,
    /// when it happens in the background, sent as a notification.
    enum Problem: String, Codable {
        case signIn, password, certificate

        var title: String { "Backup paused" }
        var text: String {
            switch self {
            case .signIn: return "The sign-in page in front of your NAS needs you again."
            case .password: return "The NAS no longer accepts your password."
            case .certificate: return "The NAS's certificate changed. Sign out and connect again to trust the new one."
            }
        }
    }

    /// A photo or video that was not backed up, and why. It is tried again on every backup.
    struct Skip: Codable, Identifiable, Equatable {
        let id: String              // the photo's id in the library
        var name: String
        var size: Int64
        var reason: String
        /// refused as too large (HTTP 413) by something between the iPhone and the NAS
        var tooLarge: Bool
        /// the address that refused it: not tried there again until "Try again now"
        var at: String? = nil
    }

    /// What a backup without the app's screens did (the Shortcuts action, background runs).
    enum QueueResult {
        case sent(Int, queued: Int, left: Int), nothingNew, off, busy, noFolder, noPro, noAccess, notSignedIn, failed(String)
    }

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
    /// also the moving part of Live Photos, as a .MOV next to the photo
    @Published var livePhotos: Bool = UserDefaults.standard.bool(forKey: "backup.live") {
        didSet { UserDefaults.standard.set(livePhotos, forKey: "backup.live"); Task { await refreshCounts() } }
    }
    /// also edited versions, next to the original (IMG_E0001.HEIC)
    @Published var edited: Bool = UserDefaults.standard.bool(forKey: "backup.edited") {
        didSet { UserDefaults.standard.set(edited, forKey: "backup.edited") }
    }
    @Published var automatic: Bool = UserDefaults.standard.bool(forKey: "backup.auto") {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "backup.auto")
            if automatic { Notifier.ask() }       // to say when a backup in the background is done or paused
        }
    }
    @Published private(set) var lastRun: Date? = UserDefaults.standard.object(forKey: "backup.last") as? Date
    /// photos handed to iOS that it is still uploading in the background
    @Published private(set) var waiting = 0
    @Published private(set) var skipped: [Skip] = PhotoBackup.loadSkipped()
    @Published private(set) var problem: Problem? = UserDefaults.standard.string(forKey: "backup.problem").flatMap(Problem.init(rawValue:))

    private var task: Task<Void, Never>?
    /// iOS 26 and later: iOS keeps a backup started in the app going after the app is left
    /// (ContinuedBackup), with its progress shown by iOS
    private var continued: AnyObject?
    private var queueing = false
    private var uploaded: Set<String> = []
    /// paths on the NAS given to a file in this backup or still being uploaded by iOS: another
    /// photo with the same name gets its own name instead (nothing on the NAS is replaced)
    private var reserved: Set<String> = []
    private var countsSoon: Task<Void, Never>?
    private var storeKey = ""
    private var account: Account?

    var running: Bool { state == .preparing || state == .running }

    // MARK: what was uploaded, per NAS and folder
    //
    // Keys: the photo's id for the photo or video itself (as in earlier versions),
    // "<id>#live" for the moving part of a Live Photo, "<id>#edit@<modified>" once its
    // edited version was handled (none, or uploaded).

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
        guard !storeKey.isEmpty else { return }
        if let data = try? JSONEncoder().encode(Array(uploaded)) { try? data.write(to: storeURL(storeKey), options: .atomic) }
    }

    /// The photo's id from a key ("<id>#live" → "<id>").
    nonisolated static func assetID(_ key: String) -> String {
        key.components(separatedBy: "#").first ?? key
    }

    private static func liveKey(_ a: PHAsset) -> String { a.localIdentifier + "#live" }
    private static func editKey(_ a: PHAsset) -> String {
        a.localIdentifier + "#edit@" + String(Int(a.modificationDate?.timeIntervalSince1970 ?? 0))
    }
    private static func isLive(_ a: PHAsset) -> Bool { a.mediaType == .image && a.mediaSubtypes.contains(.photoLive) }

    /// Something of this photo is still to be sent (the photo, its Live Photo video, its edit).
    private func needsWork(_ a: PHAsset) -> Bool {
        if !uploaded.contains(a.localIdentifier) { return true }
        if livePhotos, Self.isLive(a), !uploaded.contains(Self.liveKey(a)) { return true }
        if edited, a.hasAdjustments, !uploaded.contains(Self.editKey(a)) { return true }
        return false
    }

    /// Everything of this photo that is wanted is on the NAS (for the counts).
    private func isBackedUp(_ a: PHAsset) -> Bool {
        uploaded.contains(a.localIdentifier) && (!livePhotos || !Self.isLive(a) || uploaded.contains(Self.liveKey(a)))
    }

    // MARK: skipped photos and problems

    private static func loadSkipped() -> [Skip] {
        guard let d = UserDefaults.standard.data(forKey: "backup.skipped") else { return [] }
        return (try? JSONDecoder().decode([Skip].self, from: d)) ?? []
    }

    private func saveSkipped() {
        UserDefaults.standard.set(try? JSONEncoder().encode(skipped), forKey: "backup.skipped")
    }

    private func skip(_ s: Skip) {
        if let i = skipped.firstIndex(where: { $0.id == s.id }) { skipped[i] = s } else { skipped.append(s) }
        saveSkipped()
    }

    private func unskip(_ id: String) {
        guard skipped.contains(where: { $0.id == id }) else { return }
        skipped.removeAll { $0.id == id }
        saveSkipped()
    }

    /// A background upload was refused as too large (BackgroundUploader).
    func markSkipped(_ key: String, name: String, size: Int64, tooLarge: Bool, at address: URL?) {
        skip(Skip(id: Self.assetID(key), name: name, size: size, reason: Self.tooLargeText(account ?? SavedAccount.load(), address),
                  tooLarge: tooLarge, at: address.map(Self.addressKey)))
        waiting = max(0, waiting - 1)
    }

    /// scheme, host and port of an address (where a file was refused)
    nonisolated static func addressKey(_ url: URL) -> String {
        "\(url.scheme?.lowercased() ?? "")://\(url.host?.lowercased() ?? ""):\(url.port ?? 0)"
    }

    private static func tooLargeText(_ a: Account?, _ address: URL?) -> String {
        let place = address?.host.map { " at \($0)" } ?? ""
        if a?.second != nil {
            return "Refused as too large (HTTP 413) by the server or service\(place). It is sent over your other address when Talon uses it."
        }
        return "Refused as too large (HTTP 413) by the server or service\(place). If your NAS has another address, add it under Settings → Home & away."
    }

    /// Why a photo was skipped, or nil when the error stops the whole backup (the NAS can't
    /// be reached, the password or sign-in is no longer valid…).
    private func skipReason(_ error: Error) -> (String, Bool)? {
        if Task.isCancelled || error is CancellationError || (error as? URLError) != nil { return nil }
        if case DavError.http(413, _) = error { return (Self.tooLargeText(account, nil), true) }
        if error is DavError { return nil }
        // the photo could not be read from the library (e.g. not downloaded from iCloud)
        return ("Could not be read from the photo library (\(error.localizedDescription)). Tried again next time.", false)
    }

    /// Remembers a problem that needs the user (and tells them when the app is not open).
    func report(_ error: Error) {
        switch error {
        case DavError.signIn(denied: false): setProblem(.signIn)
        case DavError.http(401, _): setProblem(.password)
        case DavError.untrusted: setProblem(.certificate)
        default: break
        }
    }

    func setProblem(_ p: Problem?) {
        guard p != problem else { return }
        problem = p
        UserDefaults.standard.set(p?.rawValue, forKey: "backup.problem")
        if let p, UIApplication.shared.applicationState != .active {
            Notifier.post(id: "backup.problem", title: p.title, body: p.text + " Open Talon to continue.")
        }
    }

    // MARK: counts

    private func assets() -> [PHAsset] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        // the kinds chosen under Settings (Backup Photos, Backup Videos)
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
        backedUp = all.filter { isBackedUp($0) }.count
        // photos deleted from the library meanwhile are no longer listed as skipped
        if !skipped.isEmpty {
            let ids = Set(all.map(\.localIdentifier))
            let kept = skipped.filter { ids.contains($0.id) }
            if kept.count != skipped.count { skipped = kept; saveSkipped() }
        }
        waiting = await BackgroundUploader.shared.pendingAssets().count
    }

    /// A background upload finished (BackgroundUploader): that part of the photo is on the NAS.
    func markUploaded(_ key: String, store: String) {
        if store == storeKey {
            uploaded.insert(key)
            waiting = max(0, waiting - 1)
            save()
            // once after a burst of finished uploads (it looks at the whole library)
            countsSoon?.cancel()
            countsSoon = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { await refreshCounts() }
            }
        } else {
            var ids = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: storeURL(store)))) ?? [])
            ids.insert(key)
            if let data = try? JSONEncoder().encode(Array(ids)) { try? data.write(to: storeURL(store), options: .atomic) }
        }
        if !key.contains("#") { unskip(key) }
    }

    static func authorize() async -> Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s.allowsReading { return true }
        if s != .notDetermined { return false }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite).allowsReading
    }

    /// Photos still to do: not done, not being uploaded by iOS now, and not one that the
    /// address in use refused as too large (tried there again only with "Try again now").
    private func todo(_ client: DavClient, retrySkipped: Bool) async -> [PHAsset] {
        let pending = Set(await BackgroundUploader.shared.pendingAssets().map { Self.assetID($0) })
        let here = Self.addressKey(client.base)
        let tooLarge = retrySkipped ? Set<String>() : Set(skipped.filter { $0.tooLarge && $0.at == here }.map(\.id))
        return assets().filter { !pending.contains($0.localIdentifier) && !tooLarge.contains($0.localIdentifier) && needsWork($0) }
    }

    // MARK: running ("Back up now", and each time the app opens with Backup Automatically)

    /// byUser: started with a button (iOS 26 and later then keep it going after the app is
    /// left); the backup when the app opens is handed to iOS as before when the app is left
    func start(_ client: DavClient, retrySkipped: Bool = false, byUser: Bool = false) {
        guard !running, !queueing, !folder.isEmpty, Pro.shared.active else { return }
        task = Task { await run(client, retrySkipped: retrySkipped, byUser: byUser) }
    }

    func stop() {
        task?.cancel()
    }

    /// The app goes to the background during a backup that iOS does not keep going (before
    /// iOS 26): it stops here, and what is left is handed to iOS, which uploads it in the
    /// background (as many as can be prepared in the time iOS gives; the rest follow on the
    /// next backup).
    func handOff() {
        guard running, continued == nil, let old = task else { return }
        let bg = BackgroundTime()
        let work = Task { @MainActor in
            old.cancel()
            await old.value
            _ = await self.backUpInBackground(sendUntil: Date(), queueUntil: Date().addingTimeInterval(20), force: true, source: .leftApp)
            bg.end()
        }
        bg.begin("Photo backup hand-off") { work.cancel() }
    }

    /// The connection over the NAS's other address, when this one stopped answering because the
    /// phone left the home network (or came back to it); nil when there is no better one.
    private func otherAddress(_ client: DavClient, after error: Error) async -> DavClient? {
        guard DavError.isUnreachable(error), client.account.second != nil, let pw = Keychain.get("password") else { return nil }
        let best = await SavedAccount.bestAddress(client.account, access: client.access)
        guard !Account.same(best, client.base) else { return nil }
        return DavClient(account: client.account, password: pw, access: client.access, base: best)
    }

    private func run(_ startClient: DavClient, retrySkipped: Bool, byUser: Bool) async {
        var client = startClient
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
            guard let other = await otherAddress(client, after: error), (try? await other.list(folder)) != nil else {
                report(error)
                state = .failed(error.localizedDescription)
                return
            }
            client = other
        }
        setProblem(nil)
        let format = client.dateFormat
        reserved = await BackgroundUploader.shared.pendingPaths()
        let list = await todo(client, retrySkipped: retrySkipped)
        total = list.count
        state = .running
        // keep the screen on. If the app is left, iOS 26 and later keep the backup going (with
        // its progress shown by iOS); earlier ones get what is left from handOff()
        UIApplication.shared.isIdleTimerDisabled = true
        var finished = false
        if #available(iOS 26.0, *), byUser, !list.isEmpty {
            continued = ContinuedBackup.begin(total: list.count) { [weak self] in self?.task?.cancel() }
        }
        let bg = BackgroundTime()
        if continued == nil { bg.begin("Photo backup") { [weak self] in self?.task?.cancel() } }
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            bg.end()
            if #available(iOS 26.0, *) { (continued as? ContinuedBackup)?.end(success: finished) }
            continued = nil
        }
        var made = Set<String>()
        do {
            for asset in list {
                try Task.checkCancellation()
                var sending: Job?
                var switched = false
                let reservedBefore = reserved
                attempt: while true {
                do {
                    let jobs = try await prepare(asset, client, format, &made, keep: false)
                    defer { for j in jobs { try? FileManager.default.removeItem(at: j.file.deletingLastPathComponent()) } }
                    for job in jobs {
                        sending = job
                        try await client.upload(job.file, to: job.path, modified: job.date)
                        uploaded.insert(job.key)
                    }
                    if !needsWork(asset) { unskip(asset.localIdentifier) }
                    break attempt
                } catch {
                    // the address stopped answering (the phone left home): on over the other one
                    if !switched, let other = await otherAddress(client, after: error) {
                        client = other
                        switched = true
                        reserved = reservedBefore         // the same names again, now over the other address
                        continue attempt
                    }
                    guard let why = skipReason(error) else { throw error }
                    skip(Skip(id: asset.localIdentifier, name: sending?.name ?? Self.original(asset)?.originalFilename ?? "Photo",
                              size: sending?.size ?? 0, reason: why.1 ? Self.tooLargeText(account, client.base) : why.0,
                              tooLarge: why.1, at: why.1 ? Self.addressKey(client.base) : nil))
                    break attempt
                }
                }
                done += 1
                if #available(iOS 26.0, *) { (continued as? ContinuedBackup)?.update(done: done, total: total) }
                if done % 10 == 0 { save() }
            }
            save()
            finished = true
            lastRun = Date()
            UserDefaults.standard.set(lastRun, forKey: "backup.last")
            state = .done
            // finished after the app was left (iOS 26 and later keep it going)
            if UIApplication.shared.applicationState != .active, total > 0 {
                Notifier.post(id: "backup.done", title: "Photo backup",
                              body: total == 1 ? "Backed up 1 new photo or video to your NAS." : "Backed up \(total) new photos and videos to your NAS.")
            }
        } catch is CancellationError {
            save()
            state = .idle
        } catch {
            save()
            if Task.isCancelled {
                state = .idle
            } else {
                report(error)
                state = .failed(error.localizedDescription)
            }
        }
        current = ""
        await refreshCounts()
    }

    // MARK: without opening the app

    /// Backs up new photos without the app's screens: sends them itself until `sendUntil`
    /// (iOS waits with uploads handed to it from the background, often for hours), then hands
    /// what is left to iOS until `queueUntil`, which uploads them later even with the app
    /// closed. Called by iOS in the background (while charging), by the Shortcuts action and
    /// when the app is left during a backup (iOS 16-25); stops when cancelled.
    func backUpInBackground(sendUntil: Date, queueUntil: Date, force: Bool = false, source: BackgroundLog.Source) async -> QueueResult {
        tally = nil
        let result = await backUpInBackground(sendUntil: sendUntil, queueUntil: queueUntil, force: force)
        var entry = BackgroundLog.Entry(date: Date(), source: source, text: Self.text(result))
        switch result {
        case let .sent(sent, queued, _):
            entry.sent = sent
            entry.queued = queued
            entry.left = tally?.left
            entry.library = tally?.library
        case .nothingNew:
            entry.sent = 0
            entry.queued = 0
            entry.left = 0
        case .failed:
            entry.failed = true
        default:
            break
        }
        BackgroundLog.add(entry)
        // for the notification when iOS ran it (a Shortcut says it itself)
        if source == .charging, case let .sent(n, _, _) = result, n > 0 { Notifier.countUploads(n) }
        return result
    }

    /// After a run without the app's screens: what is not on the NAS yet (also what iOS is
    /// still uploading, so the number only goes down) and how many the library has.
    private var tally: (left: Int, library: Int)?

    private func backUpInBackground(sendUntil: Date, queueUntil: Date, force: Bool) async -> QueueResult {
        guard force || automatic else { return .off }
        guard Pro.shared.active else { return .noPro }
        guard !folder.isEmpty else { return .noFolder }
        guard !running, !queueing else { return .busy }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite).allowsReading else { return .noAccess }
        queueing = true
        defer { queueing = false }
        guard let client = await SavedAccount.client() else { return .notSignedIn }
        defer { client.close() }
        account = client.account
        load(client.account)
        do { _ = try await client.list(folder) } catch {
            report(error)
            return .failed(error.localizedDescription)
        }
        setProblem(nil)
        let format = client.dateFormat
        let pendingBefore = await BackgroundUploader.shared.pendingAssets().count
        reserved = await BackgroundUploader.shared.pendingPaths()
        let list = await todo(client, retrySkipped: false)
        var made = Set<String>()
        var sent = 0, queued = 0, left = 0, handled = 0
        var stopped: Error?
        for (i, asset) in list.enumerated() {
            if Task.isCancelled || Date() > queueUntil || queued >= 500 { left = list.count - i; break }
            let direct = Date() < sendUntil
            var sending: Job?
            do {
                let jobs = try await prepare(asset, client, format, &made, keep: !direct)
                if direct {
                    defer { for j in jobs { try? FileManager.default.removeItem(at: j.file.deletingLastPathComponent()) } }
                    for job in jobs {
                        sending = job
                        try await client.upload(job.file, to: job.path, modified: job.date)
                        uploaded.insert(job.key)
                        sent += 1
                    }
                    if !needsWork(asset) { unskip(asset.localIdentifier) }
                    handled += 1
                    if handled % 10 == 0 { save() }
                } else {
                    for job in jobs {
                        BackgroundUploader.shared.enqueue(job.file, request: client.uploadRequest(job.path, modified: job.date),
                                                          asset: job.key, store: storeKey)
                        queued += 1
                    }
                }
            } catch {
                if Task.isCancelled { left = list.count - i; break }
                if let why = skipReason(error) {
                    skip(Skip(id: asset.localIdentifier, name: sending?.name ?? Self.original(asset)?.originalFilename ?? "Photo",
                              size: sending?.size ?? 0, reason: why.1 ? Self.tooLargeText(account, client.base) : why.0,
                              tooLarge: why.1, at: why.1 ? Self.addressKey(client.base) : nil))
                    continue
                }
                report(error)
                stopped = error
                left = list.count - i
                break
            }
        }
        save()
        current = ""
        waiting = pendingBefore + queued
        if sent + queued > 0 {
            lastRun = Date()
            UserDefaults.standard.set(lastRun, forKey: "backup.last")
        }
        if !Task.isCancelled { await refreshCounts() }      // not when iOS is ending the run
        if let stopped, sent + queued == 0 { return .failed(stopped.localizedDescription) }
        // "left": everything not on the NAS yet, also what iOS is still uploading; the files
        // this run did not reach alone would go up whenever iOS gives some back
        var remaining = left + waiting
        if !Task.isCancelled {
            let all = assets()
            remaining = all.filter { needsWork($0) }.count
            tally = (remaining, all.count)
        }
        return sent + queued + left > 0 ? .sent(sent, queued: queued, left: remaining) : .nothingNew
    }

    private struct Job { let file: URL; let path: [String]; let date: Date; let key: String; let name: String; let size: Int64 }

    /// Makes the photo's folders and copies what is still to be sent out of the library: the
    /// photo or video, and when chosen its Live Photo video and its edited version. Parts the
    /// NAS has already count as backed up; returns the files to upload.
    private func prepare(_ asset: PHAsset, _ client: DavClient, _ format: String, _ made: inout Set<String>,
                         keep: Bool) async throws -> [Job] {
        let id = asset.localIdentifier
        guard let main = Self.original(asset) else {
            uploaded.insert(id)                       // nothing that can be copied
            return []
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let date = asset.creationDate ?? Date()
        let year = String(Calendar.current.component(.year, from: date))
        let dir = folder + [year, Self.monthFolder(date, format: format)]
        for i in folder.count..<dir.count {
            let p = Array(dir[0...i])
            let key = p.joined(separator: "/")
            if !made.contains(key) { try await client.makeFolder(p); made.insert(key) }
        }
        var jobs: [Job] = []
        do {
            if !uploaded.contains(id) {
                let job = try await place(main, as: main.originalFilename, in: dir, key: id, asset: asset, client: client, keep: keep, date: date)
                if let job { jobs.append(job) }
            }
            if livePhotos, Self.isLive(asset), !uploaded.contains(Self.liveKey(asset)) {
                if let video = resources.first(where: { $0.type == .pairedVideo }) {
                    let job = try await place(video, as: video.originalFilename, in: dir, key: Self.liveKey(asset),
                                              asset: asset, client: client, keep: keep, date: date)
                    if let job { jobs.append(job) }
                } else {
                    uploaded.insert(Self.liveKey(asset))  // no video part
                }
            }
            if edited, asset.hasAdjustments, !uploaded.contains(Self.editKey(asset)) {
                let want: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
                if main.type != want, let edit = resources.first(where: { $0.type == want }) {
                    let job = try await place(edit, as: Self.editedName(main.originalFilename, edit.originalFilename), in: dir,
                                              key: Self.editKey(asset), asset: asset, client: client, keep: keep, date: date)
                    if let job { jobs.append(job) }
                } else {
                    uploaded.insert(Self.editKey(asset))  // no edited file
                }
            }
        } catch {
            for j in jobs { try? FileManager.default.removeItem(at: j.file.deletingLastPathComponent()) }
            throw error
        }
        return jobs
    }

    /// One file of a photo: copied out of the library and given its place on the NAS. nil
    /// when the NAS has it already. A different file with the same name there (another
    /// phone, a reset counter) makes this one get the photo's own tag in its name.
    private func place(_ resource: PHAssetResource, as name: String, in dir: [String], key: String, asset: PHAsset,
                       client: DavClient, keep: Bool, date: Date) async throws -> Job? {
        current = name
        let file = try await Self.export(resource, name: name, keep: keep)
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
        var target = dir + [name]
        do {
            // a name given to another photo in this backup counts as taken by a different file
            var existing: Int64? = -1
            if !reserved.contains(client.url(target).path) { existing = try await client.size(of: target) }
            if let there = existing {
                let ext = (name as NSString).pathExtension
                let base = (name as NSString).deletingPathExtension
                let tag = String(asset.localIdentifier.prefix(8))
                let other = dir + [ext.isEmpty ? "\(base)-\(tag)" : "\(base)-\(tag).\(ext)"]
                var same = there == size
                if !same, !reserved.contains(client.url(other).path) {
                    let otherSize = try await client.size(of: other)
                    same = otherSize == size
                }
                if same {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    uploaded.insert(key)
                    return nil
                }
                target = other
            }
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        reserved.insert(client.url(target).path)
        return Job(file: file, path: target, date: date, key: key, name: name, size: size ?? 0)
    }

    /// IMG_0001.HEIC edited → IMG_E0001.HEIC (as Photos names it when exporting), else "name (edited)".
    nonisolated static func editedName(_ original: String, _ editedFile: String) -> String {
        let base = (original as NSString).deletingPathExtension
        var ext = (editedFile as NSString).pathExtension
        if ext.isEmpty { ext = (original as NSString).pathExtension }
        let name = base.hasPrefix("IMG_") ? "IMG_E" + base.dropFirst(4) : base + " (edited)"
        return ext.isEmpty ? name : name + "." + ext
    }

    /// The month's folder, written like Settings → Date format on the NAS without the day:
    /// dd-mm-yyyy → 11-2026, dd.mm.yyyy → 11.2026, yyyy-mm-dd → 2026-11 ("/" becomes "-").
    nonisolated static func monthFolder(_ date: Date, format: String) -> String {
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
    nonisolated static func original(_ asset: PHAsset) -> PHAssetResource? {
        let r = PHAssetResource.assetResources(for: asset)
        let want: [PHAssetResourceType] = asset.mediaType == .video ? [.video, .fullSizeVideo] : [.photo, .fullSizePhoto]
        for t in want { if let x = r.first(where: { $0.type == t }) { return x } }
        return r.first
    }

    /// Copies a file out of the photo library (downloading it from iCloud when needed).
    /// keep: for a background upload, in a folder iOS does not clean up meanwhile.
    nonisolated static func export(_ resource: PHAssetResource, name: String, keep: Bool) async throws -> URL {
        let base = keep
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("uploads", isDirectory: true)
            : FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: opts) { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return url
    }
}

/// Time iOS gives the app to finish work after it was left, ended exactly once (iOS closes
/// the app when it is not ended in time).
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin(_ name: String, onExpire: @escaping () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            onExpire()
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

extension PHAuthorizationStatus {
    var allowsReading: Bool { self == .authorized || self == .limited }
}

/// iOS 26 and later: a backup started in the app goes on when the app is left. iOS shows its
/// progress (and lets the user stop it) until it is done.
@available(iOS 26.0, *)
@MainActor
final class ContinuedBackup {
    static let prefix = "io.github.claudeailab.talon.continued"
    private var task: BGContinuedProcessingTask?
    private var done = 0
    private var total = 0
    private var ended = false

    /// nil when iOS does not take it now (the backup then goes on as on earlier iOS versions)
    static func begin(total: Int, onExpire: @escaping @MainActor () -> Void) -> ContinuedBackup? {
        let c = ContinuedBackup()
        c.total = total
        // a new name for every backup: iOS ends the app when one is registered twice
        let id = prefix + "." + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { t in
            MainActor.assumeIsolated {
                guard let t = t as? BGContinuedProcessingTask, !c.ended else { t.setTaskCompleted(success: true); return }
                c.task = t
                t.expirationHandler = { Task { @MainActor in onExpire() } }
                c.show()
            }
        }
        guard registered else { return nil }
        let r = BGContinuedProcessingTaskRequest(identifier: id, title: "Photo backup", subtitle: "Sending new photos to your NAS")
        r.strategy = .fail
        do { try BGTaskScheduler.shared.submit(r) } catch { return nil }
        return c
    }

    func update(done: Int, total: Int) {
        self.done = done
        self.total = total
        show()
    }

    private func show() {
        guard let task else { return }
        task.progress.totalUnitCount = Int64(max(total, 1))
        task.progress.completedUnitCount = Int64(min(done, max(total, 1)))
        task.updateTitle("Photo backup", subtitle: "\(done) of \(total) sent to your NAS")
    }

    func end(success: Bool) {
        guard !ended else { return }
        ended = true
        task?.setTaskCompleted(success: success)
        task = nil
    }
}
