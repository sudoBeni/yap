import Foundation

/// Every summary a session sent, kept so you can see what you haven't heard yet and hear
/// old ones again. A summary counts as heard once it was read to its end; until then it
/// waits, also when Yap was muted, stopped with Esc or restarted.
@MainActor
final class History: ObservableObject {
    static let shared = History()

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var date: Date
        /// The repository, as the menu groups by it.
        var root: String
        var cwd: String
        var sessionID: String?
        var title: String?
        var text: String
        var heard = false
    }

    @Published private(set) var entries: [Entry] = []

    private static let file = Paths.support.appendingPathComponent("history.json")
    private static let keep = 400
    private static let maxAge: TimeInterval = 60 * 24 * 3600

    private init() {
        if let data = try? Data(contentsOf: Self.file),
           let saved = try? JSONDecoder.history.decode([Entry].self, from: data) {
            // A bot's "NO_REPLY" was kept before Yap knew to leave it out.
            entries = saved.filter { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "NO_REPLY" }
        } else {
            entries = Self.backfill()
            save()
        }
    }

    // MARK: Changes

    /// A new summary; returns its id, so the reading can mark it heard.
    @discardableResult
    func record(_ text: String, session: Session) -> UUID {
        let entry = Entry(date: Date(), root: session.root, cwd: session.cwd, sessionID: session.id,
                          title: session.title, text: text)
        entries.append(entry)
        save()
        return entry.id
    }

    func markHeard(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].heard else { return }
        entries[index].heard = true
        save()
    }

    func markAllHeard(root: String) {
        var changed = false
        for index in entries.indices where entries[index].root == root && !entries[index].heard {
            entries[index].heard = true
            changed = true
        }
        if changed { save() }
    }

    // MARK: Questions

    func unheard(root: String) -> [Entry] { entries.filter { $0.root == root && !$0.heard } }
    func heard(root: String) -> [Entry] { entries.filter { $0.root == root && $0.heard }.reversed() }
    var unheardRoots: [String] { Array(Set(entries.filter { !$0.heard }.map(\.root))) }
    var unheardCount: Int { entries.count { !$0.heard } }
    /// Newest first, all projects.
    var recent: [Entry] { entries.reversed() }

    func name(_ entry: Entry) -> String {
        Bot.at(entry.cwd)?.name ?? Projects.shared.look(entry.root, fallbackName: (entry.root as NSString).lastPathComponent).name
    }

    /// The session it came from, live if it still runs, otherwise rebuilt enough for the intro.
    func session(_ entry: Entry) -> Session {
        if let id = entry.sessionID, let live = Agents.shared.sessions[id] { return live }
        var session = Session(id: entry.sessionID ?? entry.id.uuidString, cwd: entry.cwd, root: entry.root)
        session.title = entry.title
        session.bot = Bot.at(entry.cwd)
        session.state = .done
        return session
    }

    /// Developer aid: sample entries, not saved (see `Yap snapshot`).
    func preview(_ sample: [Entry]) { entries = sample }

    // MARK: File

    private func save() {
        let cutoff = Date().addingTimeInterval(-Self.maxAge)
        entries.removeAll { $0.heard && $0.date < cutoff }
        if entries.count > Self.keep { entries.removeFirst(entries.count - Self.keep) }
        guard let data = try? JSONEncoder.history.encode(entries) else { return }
        try? data.write(to: Self.file, options: .atomic)
    }

    /// The first time: the summaries Yap already got, from the hook's event file, all as heard.
    private static func backfill() -> [Entry] {
        guard let text = try? String(contentsOf: Paths.inbox, encoding: .utf8) else { return [] }
        var result: [Entry] = []
        for line in text.split(separator: "\n") where line.contains("\"Stop\"") {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  event["event"] as? String == "Stop", event["bot"] == nil,
                  let message = event["last_assistant_message"] as? String,
                  let reply = Reply.parse(message), !reply.say.isEmpty,
                  let cwd = event["cwd"] as? String else { continue }
            let root = event["root"] as? String ?? Paths.root(of: cwd)
            let date = Date(timeIntervalSince1970: event["at"] as? Double ?? 0)
            result.append(Entry(date: date, root: root, cwd: cwd, sessionID: event["session_id"] as? String,
                                text: reply.say, heard: true))
        }
        return Array(result.suffix(keep))
    }
}

private extension JSONEncoder {
    static var history: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }
}

private extension JSONDecoder {
    static var history: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
