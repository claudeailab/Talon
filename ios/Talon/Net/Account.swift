import Foundation
import Network
import Security

/// The NAS this app is connected to. The password is kept in the Keychain.
struct Account: Codable, Equatable {
    /// e.g. https://192.168.1.50 (no trailing slash)
    var server: URL
    var user: String
    /// SHA-256 fingerprint of the NAS's own certificate, trusted by the user ("AB:CD:…")
    var pin: String?
    /// a second address of the same NAS (home network or internet); nil when there is one
    var second: URL?
    /// the certificate trusted for the second address (nil when the phone trusts it already)
    var secondPin: String?
    /// the NAS's id (X-Talon-Id), the same on both addresses
    var nasID: String?

    var host: String { server.host ?? server.absoluteString }

    /// the trusted certificate for one of the two addresses
    func pin(for url: URL) -> String? {
        if let second, Account.same(url, second) { return secondPin }
        return pin
    }

    /// the address used at home (on the NAS's own network) and the one used elsewhere
    var homeAddress: URL { guard let second else { return server }; return Account.isLocal(second) && !Account.isLocal(server) ? second : server }
    var awayAddress: URL? { guard let second else { return nil }; return Account.same(homeAddress, server) ? second : server }

    static func same(_ a: URL, _ b: URL) -> Bool {
        a.host?.lowercased() == b.host?.lowercased() && a.port == b.port && a.scheme?.lowercased() == b.scheme?.lowercased()
    }

    /// an address on a home network: a private IP address, name.local or a name without dots
    static func isLocal(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        if h.hasSuffix(".local") || !h.contains(".") { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }

    /// shown for an http:// address
    static let plainText = "This address starts with http://, so your password and files travel unencrypted. Use https:// unless you are sure this network is private."

    /// "192.168.1.50", "nas.local:8443", "https://nas.example.com/" → a clean https URL.
    static func normalize(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") { t = "https://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        if t.lowercased().hasSuffix("/dav") { t.removeLast(4) }
        guard var c = URLComponents(string: t), c.host?.isEmpty == false else { return nil }
        c.query = nil
        c.fragment = nil
        return c.url
    }
}

/// Getting through a sign-in page in front of the NAS (any identity-aware proxy): the
/// cookies its sign-in gave for the NAS's address, sent with every request until the
/// provider ends the session. Kept in the Keychain.
struct GatePass: Codable, Equatable {
    /// a Cookie header: "name=value; name2=value2"
    var cookie = ""
    var cookieExpires: Date?

    var isEmpty: Bool { cookie.isEmpty }

    static func load() -> GatePass {
        if let s = Keychain.get("gate"), let p = try? JSONDecoder().decode(GatePass.self, from: Data(s.utf8)) { return p }
        // kept by earlier versions under another name, as the value of one cookie
        if let s = Keychain.get("cloudflare"), var p = try? JSONDecoder().decode(GatePass.self, from: Data(s.utf8)) {
            if !p.cookie.isEmpty, !p.cookie.contains("=") { p.cookie = "CF_Authorization=" + p.cookie }
            Keychain.delete("cloudflare")
            p.save()
            return p
        }
        return GatePass()
    }

    func save() {
        if isEmpty { Keychain.delete("gate"); return }
        if let d = try? JSONEncoder().encode(self), let s = String(data: d, encoding: .utf8) { Keychain.set(s, for: "gate") }
    }
}

/// An app token from the service in front of the NAS (one per provider, named by the user):
/// the headers it says to send. Sent with every request; kept in the Keychain.
struct SignInToken: Codable, Equatable, Identifiable {
    struct Header: Codable, Equatable, Identifiable {
        var id = UUID()
        var name = ""
        var value = ""
    }
    var id = UUID()
    var name = ""
    var headers: [Header] = [Header()]

    /// headers Talon sends itself: the password (Authorization) and the sign-in page's cookies
    static let reserved: Set<String> = ["authorization", "cookie", "host", "content-length", "content-type"]

    static func problem(_ h: Header) -> String? {
        let n = h.name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || h.value.isEmpty { return "Enter the name and the value of each header." }
        if reserved.contains(n.lowercased()) { return "Talon sets \(n) itself. Use the header your provider names for tokens." }
        if n.range(of: "^[A-Za-z0-9!#$%&'*+.^_`|~-]+$", options: .regularExpression) == nil { return "\(n) is not a valid header name." }
        return nil
    }

    static func load() -> [SignInToken] {
        guard let s = Keychain.get("tokens"), let t = try? JSONDecoder().decode([SignInToken].self, from: Data(s.utf8)) else { return [] }
        return t
    }

    static func save(_ tokens: [SignInToken]) {
        if tokens.isEmpty { Keychain.delete("tokens"); return }
        if let d = try? JSONEncoder().encode(tokens), let s = String(data: d, encoding: .utf8) { Keychain.set(s, for: "tokens") }
    }
}

enum Keychain {
    private static let service = "io.github.claudeailab.talon"

    /// The keychain group shared with the Share extension and the Files app extension
    /// ("TEAMID.io.github.claudeailab.talon.shared"), so they use the app's sign-in. nil when
    /// this build has no such group: everything then stays in the app's own keychain, as before.
    static let sharedGroup: String? = {
        guard let prefix = teamPrefix() else { return nil }
        let group = prefix + "io.github.claudeailab.talon.shared"
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".probe",
            kSecAttrAccount as String: "probe",
            kSecAttrAccessGroup as String: group,
        ]
        SecItemDelete(probe as CFDictionary)
        var add = probe
        add[kSecValueData as String] = Data()
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        SecItemDelete(probe as CFDictionary)
        return ok ? group : nil
    }()

    /// "TEAMID." from the group a new item gets by default
    private static func teamPrefix() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".team",
            kSecAttrAccount as String: "team",
        ]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data()
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecReturnAttributes as String] = true
        var out: AnyObject?
        let status = SecItemAdd(add as CFDictionary, &out)
        SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess, let attrs = out as? [String: Any],
              let group = attrs[kSecAttrAccessGroup as String] as? String, let dot = group.firstIndex(of: ".") else { return nil }
        return String(group[...dot])
    }

    static func set(_ value: String, for key: String) {
        delete(key)
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(value.utf8),
        ]
        if let sharedGroup {
            q[kSecAttrAccessGroup as String] = sharedGroup
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
            q.removeValue(forKey: kSecAttrAccessGroup as String)
        }
        SecItemAdd(q as CFDictionary, nil)
    }

    /// looks in every group this app or extension may read (the shared one and its own)
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
    }

    /// Moves what earlier versions kept in the app's own keychain into the shared group
    /// (once; the app calls it when it starts).
    static func shareSaved() {
        guard sharedGroup != nil, !UserDefaults.standard.bool(forKey: "keychain.shared") else { return }
        for key in ["password", "gate", "tokens", "account"] {
            if let v = get(key) { set(v, for: key) }
        }
        if get("account") == nil, let data = UserDefaults.standard.data(forKey: "account"), let s = String(data: data, encoding: .utf8) {
            set(s, for: "account")
        }
        UserDefaults.standard.set(true, forKey: "keychain.shared")
    }
}

/// The signed-in account, shared by all screens.
@MainActor
final class Session: ObservableObject {
    @Published private(set) var account: Account?
    @Published private(set) var client: DavClient?
    @Published private(set) var access = GatePass.load()
    /// the sign-in page in front of the NAS asked for a sign-in (none yet, or it expired)
    @Published var signInPrompt = false
    /// the address whose sign-in page asked (the away address)
    @Published private(set) var gateURL: URL?
    /// the NAS no longer accepts the saved password
    @Published var passwordPrompt = false
    /// app tokens for the sign-in page in front of the NAS (Settings → Advanced)
    @Published private(set) var tokens = SignInToken.load()
    /// the address in use now: the home or the away address
    @Published private(set) var route: URL?
    private var monitor: NWPathMonitor?
    private var routeCheck: Task<Void, Never>?

    init() {
        if let a = SavedAccount.load(), let pw = Keychain.get("password") {
            account = a
            // the address used last time, until the check below has picked the best one
            let last = UserDefaults.standard.string(forKey: "route.last").flatMap(URL.init(string:))
            let base = last.flatMap { u in [a.server, a.second].compactMap { $0 }.first { Account.same($0, u) } } ?? a.server
            client = makeClient(a, pw, base)
            watchNetwork()
        }
    }

    private func makeClient(_ a: Account, _ password: String, _ base: URL) -> DavClient {
        let c = DavClient(account: a, password: password, access: access, base: base)
        c.onSignInNeeded = { [weak self] in
            Task { @MainActor in
                self?.gateURL = base
                self?.signInPrompt = true
            }
        }
        c.onUnauthorized = { [weak self] in
            Task { @MainActor in self?.askPassword() }
        }
        // the address in use stopped answering (the phone left home, or came back): try the other one
        c.onUnreachable = { [weak self] in
            Task { @MainActor in self?.checkRoute() }
        }
        route = base
        UserDefaults.standard.set(base.absoluteString, forKey: "route.last")
        return c
    }

    private func save(_ a: Account) { SavedAccount.save(a) }

    private func askPassword() {
        guard client != nil, !passwordPrompt else { return }
        passwordPrompt = true
    }

    func signIn(_ a: Account, password: String, access: GatePass) {
        save(a)
        Keychain.set(password, for: "password")
        self.access = access
        access.save()
        account = a
        client = makeClient(a, password, a.server)
        watchNetwork()
    }

    /// A new sign-in through the page in front of the NAS: the connection uses it at once.
    func setAccess(_ access: GatePass) {
        self.access = access
        access.save()
        rebuild()
    }

    /// New or changed app tokens: the connection uses them at once.
    func setTokens(_ tokens: [SignInToken]) {
        self.tokens = tokens
        SignInToken.save(tokens)
        rebuild()
    }

    /// The new password, after the NAS accepted it (PasswordSheet).
    func setPassword(_ password: String) {
        Keychain.set(password, for: "password")
        passwordPrompt = false
        rebuild()
    }

    /// Adds, changes or removes (nil) the second address of the NAS.
    func setSecond(_ url: URL?, pin: String?, nasID: String?) {
        guard var a = account else { return }
        a.second = url
        a.secondPin = url == nil ? nil : pin
        if let nasID { a.nasID = nasID }
        save(a)
        account = a
        if let pw = Keychain.get("password") { client = makeClient(a, pw, a.server) }
        checkRoute()
    }

    private func rebuild() {
        if let a = account, let pw = Keychain.get("password") { client = makeClient(a, pw, route ?? a.server) }
    }

    func signOut() {
        tokens = []
        SignInToken.save([])
        UserDefaults.standard.removeObject(forKey: "account")
        UserDefaults.standard.removeObject(forKey: "route.last")
        Keychain.delete("account")
        Keychain.delete("password")
        access = GatePass()
        access.save()
        monitor?.cancel()
        monitor = nil
        client = nil
        account = nil
        route = nil
    }

    // MARK: home or away

    /// Picks the home address when it answers (on the home network), else the away address.
    /// Runs when the app opens, comes back to the front, and when the network changes.
    func checkRoute() {
        guard let a = account, a.second != nil else { return }
        routeCheck?.cancel()
        routeCheck = Task {
            let best = await SavedAccount.bestAddress(a, access: access)
            guard !Task.isCancelled, account == a, let current = client, !Account.same(current.base, best),
                  let pw = Keychain.get("password") else { return }
            client = makeClient(a, pw, best)
        }
    }

    /// Checks now which address answers and switches to it. Returns true when the connection
    /// changed, so whatever failed on the old address loads again over the new one.
    func settleRoute() async -> Bool {
        guard account?.second != nil else { return false }
        let before = client
        checkRoute()
        await routeCheck?.value
        return client !== before
    }

    private func watchNetwork() {
        guard monitor == nil else { checkRoute(); return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.checkRoute() }
        }
        m.start(queue: DispatchQueue(label: "talon.network"))
        monitor = m
    }
}

/// The signed-in NAS for work that runs without the app's screens (background backups,
/// the Shortcuts action): from the same saved settings and Keychain as the app.
enum SavedAccount {
    /// the app keeps it in its settings; the extensions read the copy in the shared keychain
    static func load() -> Account? {
        guard let data = UserDefaults.standard.data(forKey: "account") ?? Keychain.get("account").map({ Data($0.utf8) }) else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func save(_ a: Account) {
        guard let data = try? JSONEncoder().encode(a) else { return }
        UserDefaults.standard.set(data, forKey: "account")
        if let s = String(data: data, encoding: .utf8) { Keychain.set(s, for: "account") }
    }

    /// A connection over the best address (home when it answers, else away).
    static func client() async -> DavClient? {
        guard let a = load(), let pw = Keychain.get("password") else { return nil }
        let access = GatePass.load()
        let base = await bestAddress(a, access: access)
        return DavClient(account: a, password: pw, access: access, base: base)
    }

    /// The home address when it answers quickly as the same NAS, else the away address.
    static func bestAddress(_ a: Account, access: GatePass) async -> URL {
        guard let away = a.awayAddress else { return a.server }
        let home = a.homeAddress
        let probe = DavClient(account: a, password: "", access: access, base: home)
        defer { probe.close() }
        if let id = await probe.nasID(timeout: 2.5), id == a.nasID { return home }
        return away
    }
}
