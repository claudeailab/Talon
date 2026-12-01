import Foundation
import Security

/// The NAS this app is connected to. The password is kept in the Keychain.
struct Account: Codable, Equatable {
    /// e.g. https://192.168.1.50 (no trailing slash)
    var server: URL
    var user: String
    /// SHA-256 fingerprint of the NAS's own certificate, trusted by the user ("AB:CD:…")
    var pin: String?

    var host: String { server.host ?? server.absoluteString }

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

    static func set(_ value: String, for key: String) {
        delete(key)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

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
}

/// The signed-in account, shared by all screens.
@MainActor
final class Session: ObservableObject {
    @Published private(set) var account: Account?
    @Published private(set) var client: DavClient?
    @Published private(set) var access = GatePass.load()
    /// the sign-in page in front of the NAS asked for a sign-in (none yet, or it expired)
    @Published var signInPrompt = false
    /// app tokens for the sign-in page in front of the NAS (Settings → Advanced)
    @Published private(set) var tokens = SignInToken.load()

    init() {
        if let data = UserDefaults.standard.data(forKey: "account"),
           let a = try? JSONDecoder().decode(Account.self, from: data),
           let pw = Keychain.get("password") {
            account = a
            client = makeClient(a, pw)
        }
    }

    private func makeClient(_ a: Account, _ password: String) -> DavClient {
        let c = DavClient(account: a, password: password, access: access)
        c.onSignInNeeded = { [weak self] in
            Task { @MainActor in self?.signInPrompt = true }
        }
        return c
    }

    func signIn(_ a: Account, password: String, access: GatePass) {
        if let data = try? JSONEncoder().encode(a) { UserDefaults.standard.set(data, forKey: "account") }
        Keychain.set(password, for: "password")
        self.access = access
        access.save()
        client = makeClient(a, password)
        account = a
    }

    /// A new sign-in through the page in front of the NAS: the connection uses it at once.
    func setAccess(_ access: GatePass) {
        self.access = access
        access.save()
        if let a = account, let pw = Keychain.get("password") { client = makeClient(a, pw) }
    }

    /// New or changed app tokens: the connection uses them at once.
    func setTokens(_ tokens: [SignInToken]) {
        self.tokens = tokens
        SignInToken.save(tokens)
        if let a = account, let pw = Keychain.get("password") { client = makeClient(a, pw) }
    }

    func signOut() {
        tokens = []
        SignInToken.save([])
        UserDefaults.standard.removeObject(forKey: "account")
        Keychain.delete("password")
        access = GatePass()
        access.save()
        client = nil
        account = nil
    }
}

/// The signed-in NAS for work that runs without the app's screens (background backups,
/// the Shortcuts action): from the same saved settings and Keychain as the app.
enum SavedAccount {
    static func load() -> Account? {
        guard let data = UserDefaults.standard.data(forKey: "account") else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func client() -> DavClient? {
        guard let a = load(), let pw = Keychain.get("password") else { return nil }
        return DavClient(account: a, password: pw, access: GatePass.load())
    }
}
