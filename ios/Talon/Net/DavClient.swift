import CryptoKit
import Foundation
import UIKit

/// A file or folder on the NAS. `path` is relative to /dav: [] is the list of shared
/// folders, ["Photos", "2026"] a folder inside the shared folder Photos.
struct DavItem: Identifiable, Hashable {
    let name: String
    let path: [String]
    let isDir: Bool
    let size: Int64?
    let modified: Date?
    var id: String { path.joined(separator: "/") }
}

/// Something in the recycle bin. `wasIn` is the folder it was in, as a path inside /dav.
struct Deleted: Decodable, Hashable {
    struct Ref: Codable, Hashable { let volume: String; let id: String }
    let volume: String
    let id: String
    let name: String
    let wasIn: [String]
    let by: String
    let deleted: Double
    let size: Int64
    var ref: Ref { Ref(volume: volume, id: id) }
    var key: String { volume + "/" + id }
    var date: Date { Date(timeIntervalSince1970: deleted) }
    enum CodingKeys: String, CodingKey { case volume, id, name, wasIn = "was_in", by, deleted, size }
}

enum DavError: LocalizedError {
    /// the NAS uses its own certificate; the user can trust it after checking the fingerprint
    case untrusted(fingerprint: String)
    /// the NAS is behind a sign-in page that wants a sign-in, or refused the connection
    case signIn(denied: Bool)
    case http(Int, String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .untrusted: return "This NAS uses its own certificate."
        case .signIn(denied: true): return "The sign-in service in front of your NAS refused the connection. Check that your account is allowed there."
        case .signIn: return "Your NAS is behind a sign-in page. Sign in to continue."
        case let .http(code, text):
            switch code {
            case 401: return "Wrong user name or password."
            case 403: return text.isEmpty ? "You may not change this folder." : text
            case 404 where text.contains("WebDAV"): return text
            case 404: return "Not found. Is this the address of your Talon NAS?"
            case 409: return "The folder does not exist."
            case 412: return "Something with this name is already there."
            case 413: return "This file was refused as too large (HTTP 413) by the server or service at this address. If your NAS has another address, add it under Settings → Home & away."
            case 429: return text
            default: return text.isEmpty ? "The NAS answered with error \(code)." : text
            }
        case let .unreachable(text): return text
        }
    }

    /// the address in use did not answer (the phone left or joined the home network, or the NAS is off)
    static func isUnreachable(_ error: Error) -> Bool {
        if case .unreachable? = error as? DavError { return true }
        return false
    }
}

/// Talks WebDAV to Talon (https://<nas>/dav/). Signs in with the Talon user name and
/// password (Basic auth over HTTPS) and accepts the NAS's own certificate only when its
/// fingerprint matches the one the user trusted.
final class DavClient: NSObject, URLSessionTaskDelegate {
    let account: Account
    let access: GatePass
    /// the address this connection uses: the account's address or its second one
    let base: URL
    /// called when the sign-in page in front of the NAS wants a sign-in
    var onSignInNeeded: (() -> Void)?
    /// called when the NAS refuses the password (it was changed on the NAS)
    var onUnauthorized: (() -> Void)?
    /// called when the address in use does not answer: the app then tries the other address
    var onUnreachable: (() -> Void)?
    private let auth: String
    private var session: URLSession!
    private let lock = NSLock()
    private var untrusted: String?
    /// Settings → Date format on the NAS ("dd-mm-yyyy", "yyyy-mm-dd", …), from its answers
    private(set) var dateFormat = "dd-mm-yyyy"

    /// app tokens (Settings → Advanced): extra headers sent with every request
    private let extraHeaders: [(String, String)]

    init(account: Account, password: String, access: GatePass = GatePass(), base: URL? = nil) {
        self.account = account
        self.access = access
        self.base = base ?? account.server
        extraHeaders = SignInToken.load().flatMap(\.headers)
            .filter { SignInToken.problem($0) == nil }
            .map { ($0.name.trimmingCharacters(in: .whitespaces), $0.value) }
        auth = "Basic " + Data("\(account.user):\(password)".utf8).base64EncodedString()
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 6 * 3600
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    // MARK: URLs and requests

    func url(_ path: [String], dir: Bool = false) -> URL {
        var u = base.appendingPathComponent("dav")
        for p in path { u.appendPathComponent(p) }
        if dir || path.isEmpty { u = URL(string: u.absoluteString + "/") ?? u }
        return u
    }

    private func request(_ method: String, _ path: [String], dir: Bool = false) -> URLRequest {
        var r = URLRequest(url: url(path, dir: dir))
        r.httpMethod = method
        r.setValue(auth, forHTTPHeaderField: "Authorization")
        if !access.cookie.isEmpty { r.setValue(access.cookie, forHTTPHeaderField: "Cookie") }
        for (n, v) in extraHeaders { r.setValue(v, forHTTPHeaderField: n) }
        return r
    }

    private func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (d, rsp) = try await session.data(for: r)
            guard let h = rsp as? HTTPURLResponse else { throw DavError.unreachable("No answer from the NAS.") }
            if let f = h.value(forHTTPHeaderField: "X-Talon-Date-Format"), !f.isEmpty {
                lock.lock(); dateFormat = f; lock.unlock()
            }
            return (d, h)
        } catch {
            throw mapped(error)
        }
    }

    private func mapped(_ error: Error) -> Error {
        if error is DavError { return error }
        lock.lock(); let fp = untrusted; lock.unlock()
        if let fp, (error as? URLError)?.code == .cancelled || (error as? URLError)?.code == .serverCertificateUntrusted {
            return DavError.untrusted(fingerprint: fp)
        }
        if let u = error as? URLError {
            switch u.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost:
                onUnreachable?()
                return DavError.unreachable("Talon can't be reached at \(base.host ?? account.host). Check the address and that you are on the right network.")
            default:
                return DavError.unreachable(u.localizedDescription)
            }
        }
        return error
    }

    private func ok(_ data: Data, _ r: HTTPURLResponse, _ allowed: Set<Int> = []) throws {
        // a sign-in page in front of the NAS sends the app there; it is not followed (see below)
        if (300..<400).contains(r.statusCode), isSignInPage(r.value(forHTTPHeaderField: "Location")) {
            onSignInNeeded?()
            throw DavError.signIn(denied: false)
        }
        // refused by that service, not by Talon (Talon's WebDAV answers always carry a DAV header)
        if r.statusCode == 403, r.value(forHTTPHeaderField: "DAV") == nil {
            throw DavError.signIn(denied: true)
        }
        if (200..<300).contains(r.statusCode) || allowed.contains(r.statusCode) { return }
        if r.statusCode == 401 { onUnauthorized?() }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw DavError.http(r.statusCode, text.count < 300 ? text : "")
    }

    // MARK: WebDAV

    /// The items in a folder (the shared folders when `path` is empty).
    func list(_ path: [String]) async throws -> [DavItem] {
        var r = request("PROPFIND", path, dir: true)
        r.setValue("1", forHTTPHeaderField: "Depth")
        r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop>\
        <d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
        """.utf8)
        let (data, resp) = try await send(r)
        try ok(data, resp)
        let items = PropfindParser.parse(data)
        return items
            .filter { $0.path != path }
            .sorted { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
    }

    /// Downloads a file into a temporary folder and returns where it is.
    func download(_ item: DavItem) async throws -> URL {
        let r = request("GET", item.path)
        do {
            let (tmp, resp) = try await session.download(for: r)
            guard let h = resp as? HTTPURLResponse else { throw DavError.unreachable("No answer from the NAS.") }
            try ok(Data(), h)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(item.name)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        } catch {
            throw mapped(error)
        }
    }

    /// Uploads a file; `modified` keeps the original date on the NAS.
    func upload(_ file: URL, to path: [String], modified: Date? = nil) async throws {
        var r = request("PUT", path)
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let modified { r.setValue(String(Int(modified.timeIntervalSince1970)), forHTTPHeaderField: "X-OC-MTime") }
        do {
            let (data, resp) = try await session.upload(for: r, fromFile: file)
            guard let h = resp as? HTTPURLResponse else { throw DavError.unreachable("No answer from the NAS.") }
            try ok(data, h)
            // only Talon's own answer (it always carries a DAV header) means the file arrived,
            // not a page of a service in front of the NAS
            if h.value(forHTTPHeaderField: "DAV") == nil {
                onSignInNeeded?()
                throw DavError.signIn(denied: false)
            }
        } catch {
            throw mapped(error)
        }
    }

    private struct Found: Decodable {
        struct Hit: Decodable { let path: [String]; let folder: Bool; let size: Int64?; let modified: Double? }
        let results: [Hit]
        let more: Bool
    }

    /// Files and folders whose name contains the text, in a folder and below it, found by
    /// the NAS (?search=); `more` when it stopped early (many matches or a very large folder).
    func search(_ text: String, in path: [String]) async throws -> (items: [DavItem], more: Bool) {
        var r = request("GET", path, dir: true)
        guard var c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false) else { return ([], false) }
        c.queryItems = [URLQueryItem(name: "search", value: text)]
        r.url = c.url
        let (data, resp) = try await send(r)
        try ok(data, resp)
        guard let f = try? JSONDecoder().decode(Found.self, from: data) else {
            throw DavError.unreachable("This NAS cannot search yet. Update Talon to the latest version.")
        }
        let items = f.results.map { h in
            DavItem(name: h.path.last ?? "", path: h.path, isDir: h.folder, size: h.size,
                    modified: h.modified.map { Date(timeIntervalSince1970: $0) })
        }
        return (items, f.more)
    }

    private static let thumbs = NSCache<NSString, UIImage>()

    /// A picture's small preview, made by the NAS (?thumb=); nil when it has none.
    func thumbnail(_ item: DavItem, size: Int = 160) async -> UIImage? {
        let key = "\(item.id)|\(item.modified?.timeIntervalSince1970 ?? 0)|\(size)" as NSString
        if let hit = Self.thumbs.object(forKey: key) { return hit }
        var r = request("GET", item.path)
        guard var c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false) else { return nil }
        c.queryItems = [URLQueryItem(name: "thumb", value: String(size))]
        r.url = c.url
        guard let (data, resp) = try? await session.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200, let img = UIImage(data: data) else { return nil }
        Self.thumbs.setObject(img, forKey: key)
        return img
    }

    /// The request for an upload that iOS sends in the background (BackgroundUploader).
    func uploadRequest(_ path: [String], modified: Date?) -> URLRequest {
        var r = request("PUT", path)
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let modified { r.setValue(String(Int(modified.timeIntervalSince1970)), forHTTPHeaderField: "X-OC-MTime") }
        return r
    }

    /// Creates a folder; an existing one is fine.
    func makeFolder(_ path: [String]) async throws {
        let (data, resp) = try await send(request("MKCOL", path, dir: true))
        try ok(data, resp, [405])
    }

    /// Deletes a file or folder; when it went to the recycle bin, where it is there (for Undo).
    @discardableResult
    func delete(_ item: DavItem) async throws -> Deleted.Ref? {
        let (data, resp) = try await send(request("DELETE", item.path, dir: item.isDir))
        try ok(data, resp)
        guard let h = resp.value(forHTTPHeaderField: "X-Talon-Recycled")?.removingPercentEncoding,
              let slash = h.firstIndex(of: "/") else { return nil }
        return Deleted.Ref(volume: String(h[..<slash]), id: String(h[h.index(after: slash)...]))
    }

    // MARK: recycle bin

    struct RecycleBin: Decodable {
        let keepDays: Int
        let items: [Deleted]
        enum CodingKeys: String, CodingKey { case keepDays = "keep_days", items }
    }

    /// What this user deleted (an administrator: everything), newest first.
    func recycleBin() async throws -> RecycleBin {
        var r = request("GET", [], dir: true)
        r.url = URL(string: r.url!.absoluteString + "?recycle=list")
        let (data, resp) = try await send(r)
        try ok(data, resp)
        guard let bin = try? JSONDecoder().decode(RecycleBin.self, from: data) else {
            throw DavError.unreachable("This NAS cannot show the recycle bin yet. Update Talon to the latest version.")
        }
        return bin
    }

    /// Restores items, or deletes them for good (`restore: false`).
    func recycle(_ refs: [Deleted.Ref], restore: Bool) async throws {
        var r = request("POST", [], dir: true)
        r.url = URL(string: r.url!.absoluteString + "?recycle=" + (restore ? "restore" : "delete"))
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(["items": refs])
        let (data, resp) = try await send(r)
        try ok(data, resp)
    }

    // MARK: duplicates (in the user's own folder only; the NAS decides which folder that is)

    /// The folder, a search running or its result, and the earlier fixes.
    func duplicates() async throws -> Duplicates {
        var r = request("GET", [], dir: true)
        r.url = URL(string: r.url!.absoluteString + "?duplicates=info")
        let (data, resp) = try await send(r)
        if resp.statusCode == 405 || resp.statusCode == 404 { throw DavError.unreachable(Duplicates.oldNAS) }
        try ok(data, resp)
        guard let d = try? JSONDecoder().decode(Duplicates.self, from: data) else {
            throw DavError.unreachable(Duplicates.oldNAS)
        }
        return d
    }

    /// scan, stop, apply (scan, choices) or undo (fix).
    func duplicates(_ action: String, _ body: [String: Any] = [:]) async throws {
        var r = request("POST", [], dir: true)
        r.url = URL(string: r.url!.absoluteString + "?duplicates=" + action)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await send(r)
        try ok(data, resp)
    }

    /// The size of a file on the NAS, or nil when there is none.
    func size(of path: [String]) async throws -> Int64? {
        let (data, resp) = try await send(request("HEAD", path))
        if resp.statusCode == 404 { return nil }
        try ok(data, resp)
        return resp.expectedContentLength >= 0 ? resp.expectedContentLength : 0
    }

    /// Moves or copies an item to another path (also renames: the same folder, a new name).
    /// An item already there is not replaced: that is an error (412).
    func move(_ item: DavItem, to path: [String], copy: Bool = false) async throws {
        var r = request(copy ? "COPY" : "MOVE", item.path, dir: item.isDir)
        r.setValue(url(path, dir: item.isDir).absoluteString, forHTTPHeaderField: "Destination")
        r.setValue("F", forHTTPHeaderField: "Overwrite")
        r.setValue("infinity", forHTTPHeaderField: "Depth")
        let (data, resp) = try await send(r)
        try ok(data, resp)
    }

    /// The NAS's id (X-Talon-Id), asked without the password, so an address that leads
    /// somewhere else never gets it. Throws when the address can't be reached, has a
    /// certificate that is not trusted yet, or a sign-in page in front of it.
    func identify(timeout: TimeInterval = 15) async throws -> String? {
        var r = request("OPTIONS", [], dir: true)
        r.setValue(nil, forHTTPHeaderField: "Authorization")
        r.timeoutInterval = timeout
        let (data, resp) = try await send(r)
        if (300..<400).contains(resp.statusCode), isSignInPage(resp.value(forHTTPHeaderField: "Location")) {
            throw DavError.signIn(denied: false)
        }
        if resp.statusCode == 403, resp.value(forHTTPHeaderField: "DAV") == nil { throw DavError.signIn(denied: true) }
        _ = data
        let id = resp.value(forHTTPHeaderField: "X-Talon-Id")
        return id?.isEmpty == false ? id : nil
    }

    /// The NAS's id when it answers within the time, else nil (choosing home or away).
    func nasID(timeout: TimeInterval) async -> String? {
        try? await identify(timeout: timeout)
    }

    /// A request for a file's bytes, signed in (the video player streams with it).
    func fileRequest(_ path: [String]) -> URLRequest { request("GET", path) }

    /// Ends this connection once its requests are done (a short-lived one, e.g. a check).
    func close() { session.finishTasksAndInvalidate() }

    // MARK: a sign-in page in front of the NAS

    /// A redirect away from Talon's WebDAV: another address, or a path outside /dav (Talon
    /// itself only redirects within /dav, e.g. http → https).
    func isSignInPage(_ location: String?) -> Bool {
        guard let location, let u = URL(string: location, relativeTo: base) else { return false }
        return u.host?.lowercased() != base.host?.lowercased() || !u.path.hasPrefix("/dav")
    }

    /// Redirects to a sign-in page are not followed: the app signs in with its own screen.
    /// Other redirects (e.g. http → https) are.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if isSignInPage(request.url?.absoluteString) { completionHandler(nil); return }
        // keep the sign-in headers on the new address of the same NAS
        var r = request
        if request.url?.host == base.host, let original = task.originalRequest {
            for h in ["Authorization", "Cookie"] + extraHeaders.map({ $0.0 }) {
                if let v = original.value(forHTTPHeaderField: h) { r.setValue(v, forHTTPHeaderField: h) }
            }
        }
        completionHandler(r)
    }

    // MARK: certificate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = evaluate(challenge)
        completionHandler(disposition, credential)
    }

    /// The certificate check for this connection (also used by the video player).
    func evaluate(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        // a certificate the phone trusts already (e.g. from a public certificate authority)
        if SecTrustEvaluateWithError(trust, nil) {
            return (.useCredential, URLCredential(trust: trust))
        }
        let fp = Self.fingerprint(trust)
        if let fp, fp == account.pin(for: base) {
            return (.useCredential, URLCredential(trust: trust))
        }
        lock.lock(); untrusted = fp; lock.unlock()
        return (.cancelAuthenticationChallenge, nil)
    }

    static func fingerprint(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// Reads a PROPFIND answer (multistatus) into items.
private final class PropfindParser: NSObject, XMLParserDelegate {
    private var items: [DavItem] = []
    private var text = ""
    private var href = ""
    private var length: Int64?
    private var modified: Date?
    private var isDir = false

    static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    static func parse(_ data: Data) -> [DavItem] {
        let p = PropfindParser()
        let x = XMLParser(data: data)
        x.shouldProcessNamespaces = true
        x.delegate = p
        x.parse()
        return p.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "response": href = ""; length = nil; modified = nil; isDir = false
        case "collection": isDir = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": href = t
        case "getcontentlength": length = Int64(t)
        case "getlastmodified": modified = Self.httpDate.date(from: t)
        case "response":
            // "/dav/Photos/2026/IMG_1.HEIC" (or a full URL) → ["Photos", "2026", "IMG_1.HEIC"]
            var p = URL(string: href)?.path(percentEncoded: true) ?? href
            if let r = p.range(of: "/dav") { p = String(p[r.upperBound...]) }
            let parts = p.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            items.append(DavItem(name: parts.last ?? "Talon", path: parts, isDir: isDir, size: isDir ? nil : length, modified: modified))
        default: break
        }
        text = ""
    }
}
