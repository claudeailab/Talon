import Foundation

/// What the backups without the app's screens did and when (the last 30), shown on the
/// Photos tab: whether automatic backup works can be seen, not guessed.
enum BackgroundLog {
    enum Source: String, Codable {
        /// iOS woke Talon while the iPhone was charging
        case charging
        /// the Shortcuts action
        case shortcut
        /// the app was left during a backup
        case leftApp

        var title: String {
            switch self {
            case .charging: return "While charging"
            case .shortcut: return "Shortcuts"
            case .leftApp: return "After leaving Talon"
            }
        }
    }

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        let date: Date
        let source: Source
        let text: String
    }

    private static let defaults = UserDefaults.standard
    private static let key = "backup.log"

    static func load() -> [Entry] {
        guard let d = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: d)) ?? []
    }

    static func add(_ source: Source, _ text: String) {
        var all = load()
        all.insert(Entry(date: Date(), source: source, text: text), at: 0)
        defaults.set(try? JSONEncoder().encode(Array(all.prefix(30))), forKey: key)
    }
}
