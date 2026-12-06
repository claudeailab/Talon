import Foundation

/// Duplicates in the user's own folder, as the NAS reports them (talon/dupes.py):
/// only files with exactly the same contents; the NAS checks everything again before it
/// moves a copy, and always keeps one.
struct Duplicates: Decodable {
    static let oldNAS = "This NAS cannot find duplicates yet. Update Talon to the latest version."

    struct Folder: Decodable { let share: String }

    struct Progress: Decodable {
        let state: String
        let phase: String?
        let done: Int?
        let total: Int?
        let moved: Int?
        let skipped: Int?
        let error: String?
        var running: Bool { state == "scanning" || state == "fixing" || state == "busy" }
    }

    struct File: Decodable, Hashable {
        let path: String
        let modified: Double
        let writable: Bool
        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    struct Group: Decodable, Identifiable {
        let id: String
        let size: Int64
        let keep: Int
        let reason: String
        let fixable: Bool
        let files: [File]
    }

    struct Result: Decodable {
        let id: String
        let at: Double
        let files: Int
        let stopped: Bool
        let groups: [Group]
        let more: Int?
    }

    struct Fix: Decodable, Identifiable {
        let id: String
        let at: Double
        let bytes: Int64
        let skipped: Int
        let undone: Double?
        let count: Int
    }

    let folders: [Folder]
    let progress: Progress
    let result: Result?
    let fixes: [Fix]

    /// "Maria", "Maria and Work"
    var folderNames: String {
        let n = folders.map(\.share)
        return n.count <= 1 ? (n.first ?? "") : n.dropLast().joined(separator: ", ") + " and " + n.last!
    }

    /// The copies that would go with Talon's suggestions: every file but the kept one that may be changed.
    var extraCopies: Int {
        (result?.groups ?? []).reduce(0) { n, g in n + g.files.enumerated().filter { $0.offset != g.keep && $0.element.writable }.count }
    }
}
