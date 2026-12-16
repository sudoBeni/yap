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
        /// What the reply is about, in a few words (its `title:` line).
        var headline: String?
        /// What it showed while it spoke (see `Visual`).
        var visuals: [Visual]?
        /// The whole reply as written (without its Yap block), when it says more than `text`.
        var body: String?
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
    func record(_ text: String, session: Session, headline: String? = nil, visuals: [Visual] = [],
                body: String? = nil) -> UUID {
        let entry = Entry(date: Date(), root: session.root, cwd: session.cwd, sessionID: session.id,
                          title: session.title, text: text, headline: headline, visuals: visuals.isEmpty ? nil : visuals,
                          body: body)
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

    /// The newest few of a project, newest first.
    func latest(root: String, count: Int = 5) -> [Entry] {
        Array(entries.lazy.reversed().filter { $0.root == root }.prefix(count))
    }

    /// A short name for an entry: its headline, else its first sentence without the lead-in.
    static func label(_ entry: Entry) -> String {
        if let headline = entry.headline, !headline.isEmpty { return headline }
        return derivedLabel(entry.text)
    }

    static func derivedLabel(_ text: String) -> String {
        // A bot's reply: a heading near the top says best what it is about; else the first text.
        let blocks = Markup(text).blocks.filter {
            if case .code = $0.kind { return false }
            if case .rule = $0.kind { return false }
            return true
        }
        let heading = blocks.prefix(3).first { if case .heading = $0.kind { return true } else { return false } }
        let ns = text as NSString
        var line = (heading ?? blocks.first).map { Markup.plain(ns.substring(with: $0.range)) } ?? ""
        line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = line as NSString
        if heading == nil, let first = Chunker.sentenceRanges(in: plain, within: NSRange(location: 0, length: plain.length)).first {
            line = plain.substring(with: first).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // "Du hast gefragt, ob …" says nothing in a list: what comes after it does.
        let leadIns = [#"^(Du|Sie) (hast|hattest|wolltest|willst|möchtest|hast mich|hattest mich) [^,]{0,40}?(gefragt|gebeten|wissen wollen|wollen)?,\s*(ob|dass|wie|was|warum|wo|wann|welche[rsmn]?)?\s*"#,
                        #"^(Du|Sie) (wolltest|willst|möchtest),?\s*(dass|wissen,?\s*(ob|wie|was))?\s*"#,
                        #"^You (asked|wanted)( me)?( to| whether| if| how| what)?\s*"#]
        for pattern in leadIns {
            if let match = line.range(of: pattern, options: [.regularExpression, .caseInsensitive]), match.upperBound < line.endIndex {
                line = String(line[match.upperBound...])
                break
            }
        }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " .:!"))
        if let first = line.first { line = first.uppercased() + line.dropFirst() }
        guard line.count > 64 else { return line }
        let cut = line.prefix(64)
        return (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? String(cut)) + " …"
    }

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
