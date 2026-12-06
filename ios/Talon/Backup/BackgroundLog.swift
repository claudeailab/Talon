import Foundation

/// What the backups without the app's screens did and when (the last 7 days), shown on the
/// Photos tab one line per night or day: whether automatic backup works can be seen, not guessed.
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
        /// sent by Talon itself, handed to iOS, not on the NAS yet, in the library (nil: older entries, or not a backup)
        var sent: Int?
        var queued: Int?
        var left: Int?
        var library: Int?
        var failed: Bool?
    }

    private static let defaults = UserDefaults.standard
    private static let key = "backup.log"

    static func load() -> [Entry] {
        guard let d = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: d)) ?? []
    }

    static let keepDays = 7

    static func add(_ entry: Entry) {
        let since = Date().addingTimeInterval(-Double(keepDays) * 86400)
        let all = [entry] + load().filter { $0.date > since }
        defaults.set(try? JSONEncoder().encode(Array(all.prefix(1000))), forKey: key)
    }

    /// Runs close together (less than 2 hours apart, from the same cause) as one night or day.
    struct Stretch: Identifiable {
        let runs: [Entry]                       // newest first
        var id: UUID { runs[0].id }
        var source: Source { runs[0].source }
        var first: Date { runs[runs.count - 1].date }
        var last: Date { runs[0].date }
        var sent: Int { runs.reduce(0) { $0 + ($1.sent ?? 0) } }
        var queued: Int { runs.reduce(0) { $0 + ($1.queued ?? 0) } }
        var counted: Bool { runs.contains { $0.sent != nil } }
        var left: Int? { runs.first { $0.left != nil }?.left }
        var library: Int? { runs.first { $0.library != nil }?.library }
        /// the newest run says what went wrong, when nothing was sent
        var problem: Entry? { sent + queued == 0 ? runs.first { $0.failed == true } : nil }

        var isNight: Bool {
            let h = Calendar.current.component(.hour, from: first)
            return h >= 20 || h < 6
        }

        /// "Last night", "Friday night", "Today", "Friday", "28 Nov"
        var title: String {
            let cal = Calendar.current
            var day = first
            if isNight, cal.component(.hour, from: first) < 6 { day = cal.date(byAdding: .day, value: -1, to: first) ?? first }
            let night = isNight ? " night" : ""
            if cal.isDateInToday(day) { return isNight ? "Tonight" : "Today" }
            if cal.isDateInYesterday(day) { return isNight ? "Last night" : "Yesterday" }
            let week = cal.date(byAdding: .day, value: -6, to: Date()) ?? Date()
            if day > week { return day.formatted(.dateTime.weekday(.wide)) + night }
            return day.formatted(.dateTime.day().month(.abbreviated)) + night
        }

        /// "04:16–08:18", or one time
        var times: String {
            let a = first.formatted(date: .omitted, time: .shortened)
            let b = last.formatted(date: .omitted, time: .shortened)
            return a == b ? a : "\(a)–\(b)"
        }

        /// At this pace, how many more nights or days until everything is on the NAS.
        var toGo: Int? {
            guard let left, left > 0, sent + queued > 0 else { return nil }
            return Int((Double(left) / Double(sent + queued)).rounded(.up))
        }
    }

    static func stretches(_ entries: [Entry]) -> [Stretch] {
        var out: [[Entry]] = []
        for e in entries {
            if var cur = out.last, let oldest = cur.last, oldest.source == e.source, oldest.date.timeIntervalSince(e.date) < 2 * 3600 {
                cur.append(e)
                out[out.count - 1] = cur
            } else {
                out.append([e])
            }
        }
        return out.map { Stretch(runs: $0) }
    }
}
