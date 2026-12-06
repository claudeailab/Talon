import Foundation

/// What the backups without the app's screens did and when (the last 7 days), shown on the
/// Photos tab one line per day: whether automatic backup works can be seen, not guessed.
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

    /// All runs of one calendar day, whatever started them: one line on the Photos tab.
    struct Stretch: Identifiable {
        let runs: [Entry]                       // newest first
        var id: UUID { runs[0].id }
        var first: Date { runs[runs.count - 1].date }
        var last: Date { runs[0].date }
        var sent: Int { runs.reduce(0) { $0 + ($1.sent ?? 0) } }
        var queued: Int { runs.reduce(0) { $0 + ($1.queued ?? 0) } }
        var counted: Bool { runs.contains { $0.sent != nil } }
        var left: Int? { runs.first { $0.left != nil }?.left }
        var library: Int? { runs.first { $0.library != nil }?.library }
        /// the newest run says what went wrong, when nothing was sent
        var problem: Entry? { sent + queued == 0 ? runs.first { $0.failed == true } : nil }

        /// "While charging, Shortcuts": what started the runs, the most frequent first
        var sources: String {
            var count: [Source: Int] = [:]
            for r in runs { count[r.source, default: 0] += 1 }
            return count.sorted { $0.value > $1.value }.map { $0.key.title }.joined(separator: ", ")
        }

        /// "Today", "Yesterday", "Friday", "28 Nov"
        var title: String {
            let cal = Calendar.current
            if cal.isDateInToday(first) { return "Today" }
            if cal.isDateInYesterday(first) { return "Yesterday" }
            let week = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: Date())) ?? Date()
            if first >= week { return first.formatted(.dateTime.weekday(.wide)) }
            return first.formatted(.dateTime.day().month(.abbreviated))
        }

        /// "04:16–08:18", or one time
        var times: String {
            let a = first.formatted(date: .omitted, time: .shortened)
            let b = last.formatted(date: .omitted, time: .shortened)
            return a == b ? a : "\(a)–\(b)"
        }

        /// At this pace, how many more days until everything is on the NAS.
        var toGo: Int? {
            guard let left, left > 0, sent + queued > 0 else { return nil }
            return Int((Double(left) / Double(sent + queued)).rounded(.up))
        }
    }

    static func stretches(_ entries: [Entry]) -> [Stretch] {
        let cal = Calendar.current
        var out: [[Entry]] = []
        for e in entries {
            if var cur = out.last, let newest = cur.first, cal.isDate(newest.date, inSameDayAs: e.date) {
                cur.append(e)
                out[out.count - 1] = cur
            } else {
                out.append([e])
            }
        }
        return out.map { Stretch(runs: $0) }
    }

}
