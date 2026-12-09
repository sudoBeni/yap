import Foundation

/// Where Yap keeps its files. The hook (a separate, short-lived process) and
/// the app both use them, so everything here is plain file access.
enum Paths {
    static let support: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yap", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    /// Events from the hook, one JSON object per line; the app follows it.
    static let inbox = support.appendingPathComponent("events.jsonl")
    static let items = support.appendingPathComponent("items.json")

    /// The repository a folder belongs to, so worktrees and subfolders share
    /// their open items: the folder with `.git` (a worktree's `.git` file points
    /// to the main repository).
    static func root(of folder: String) -> String {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: folder).standardizedFileURL
        while url.path != "/" {
            let git = url.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue, let text = try? String(contentsOf: git, encoding: .utf8),
                   let line = text.components(separatedBy: .newlines).first(where: { $0.hasPrefix("gitdir:") }) {
                    // gitdir: /repo/.git/worktrees/<name> → /repo
                    let gitdir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    if let range = gitdir.range(of: "/.git/worktrees/") { return String(gitdir[..<range.lowerBound]) }
                }
                return url.path
            }
            url.deleteLastPathComponent()
        }
        return folder
    }
}

/// Something the agent left for the user: a decision to make or a thing to do.
struct OpenItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case todo, decision
    }

    enum State: String, Codable {
        case open
        /// You answered; the answer is on its way to the session or arrived there.
        case answered
        case done
    }

    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String?
    var state: State = .open
    var created = Date()
    /// The repository it belongs to, and the session that raised it.
    var root: String
    var sessionID: String?
    var sessionTitle: String?
    /// Your answer to a decision.
    var answer: String?
    /// What you wrote beside your answers when you sent them; it travels with them.
    var comment: String?
    /// The answer reached the session (sent to an Orca chat, or handed to the
    /// agent with your next prompt).
    var delivered = false
    /// What the agent says it did, when it closed the item.
    var doneNote: String?
    var closed: Date?

    /// Short handle the agent uses to report an item as done: "#ab12".
    var ref: String { "#" + id.uuidString.prefix(4).lowercased() }
    var project: String { (root as NSString).lastPathComponent }
    var isOpen: Bool { state == .open }
}

/// The items, in one JSON file. Writes take a lock, since the hook marks answers
/// delivered and the command line closes items while the app is running.
enum ItemFile {
    static func load() -> [OpenItem] { read() ?? [] }

    /// The saved items; nil when there is a file that can't be read as items.
    private static func read() -> [OpenItem]? {
        guard let data = try? Data(contentsOf: Paths.items) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([OpenItem].self, from: data)
    }

    /// Loads, changes and saves the items under a lock; returns the result.
    @discardableResult
    static func update(_ change: (inout [OpenItem]) -> Void) -> [OpenItem] {
        let lock = open(Paths.support.appendingPathComponent(".items.lock").path, O_CREAT | O_RDWR, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        var items: [OpenItem]
        if let saved = read() {
            items = saved
        } else {
            // A file Yap can't read (damaged, or written by a newer Yap) is put aside, not overwritten.
            let aside = Paths.support.appendingPathComponent("items.unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.copyItem(at: Paths.items, to: aside)
            items = []
        }
        change(&items)
        // Closed items stay a week, for the record; then they go.
        let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
        items.removeAll { !$0.isOpen && ($0.closed ?? $0.created) < cutoff && ($0.state == .done || $0.delivered) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(items) { try? data.write(to: Paths.items, options: .atomic) }
        return items
    }
}
