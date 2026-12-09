import Foundation

/// Open items from the command line, for the yap-check skill and bots that tidy up:
///
///     Yap list  [--root <repo>] [--all] [--json]
///     Yap done  <#ref>... [--note '...'] [--root <repo>]
///     Yap add   --root <repo> --kind todo|decide --title '...' [--detail '...']
///     Yap merge <#ref>... --title '...' [--detail '...'] [--kind todo|decide] [--root <repo>]
///
/// Writes go through `ItemFile.update` (the lock the app and the hook use), then the running app is
/// told to reload, keeping answers you are typing.
enum ItemsCommand {
    static let changed = Notification.Name("dev.slackers.yap.items")

    static func run(_ command: String, _ arguments: [String]) -> Never {
        let options = Options(arguments)
        switch command {
        case "list": list(options)
        case "done": done(options)
        case "add": add(options)
        case "merge": merge(options)
        default: fail("unbekannter Befehl \(command)")
        }
    }

    // MARK: Commands

    private static func list(_ o: Options) -> Never {
        let items = ItemFile.load().filter { (o.flags.contains("all") || $0.isOpen) && (o.root == nil || $0.root == o.root) }
        if o.flags.contains("json") {
            let rows: [[String: Any]] = items.map { item in
                var row: [String: Any] = ["ref": item.ref, "kind": item.kind == .todo ? "todo" : "decide",
                                          "title": item.title, "state": item.state.rawValue, "root": item.root,
                                          "created": ISO8601DateFormatter().string(from: item.created)]
                if let detail = item.detail { row["detail"] = detail }
                if let session = item.sessionID { row["session"] = session }
                if let title = item.sessionTitle { row["sessionTitle"] = title }
                if let answer = item.answer { row["answer"] = answer }
                if let note = item.doneNote { row["doneNote"] = note }
                return row
            }
            let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])) ?? Data("[]".utf8)
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        }
        guard !items.isEmpty else {
            print("Keine offenen Punkte.")
            exit(0)
        }
        for group in Dictionary(grouping: items, by: \.root).sorted(by: { $0.key < $1.key }) {
            print("\(group.key)")
            for item in group.value.sorted(by: { $0.created < $1.created }) {
                let state = item.isOpen ? "" : " [\(item.state.rawValue)]"
                print("  \(item.ref) \(item.kind == .todo ? "todo  " : "decide"): \(item.title)\(state)")
            }
        }
        exit(0)
    }

    private static func done(_ o: Options) -> Never {
        guard !o.refs.isEmpty else { fail("welche Punkte? z. B. Yap done #ab12 #cd34 --note '…'") }
        let note = o.values["note"] ?? "Von Hand geschlossen"
        var closed: [OpenItem] = []
        var problem: String?
        ItemFile.update { items in
            guard let indices = resolve(o.refs, in: items, root: o.root, problem: &problem) else { return }
            for i in indices {
                items[i].state = .done
                items[i].doneNote = note
                items[i].closed = Date()
                closed.append(items[i])
            }
        }
        if let problem { fail(problem) }
        notifyApp()
        for item in closed { print("✓ \(item.ref) \(item.title)") }
        exit(0)
    }

    private static func add(_ o: Options) -> Never {
        guard let root = o.root else { fail("--root <repo> fehlt") }
        guard let title = o.values["title"], !title.isEmpty else { fail("--title fehlt") }
        guard let kind = kind(o.values["kind"]) else { fail("--kind todo oder decide") }
        var item = OpenItem(kind: kind, title: title, detail: o.values["detail"], root: root)
        item.sessionTitle = o.values["session-title"]
        var existing: OpenItem?
        ItemFile.update { items in
            existing = items.first { $0.isOpen && $0.root == root && $0.title == title }
            if existing == nil { items.append(item) }
        }
        if let existing {
            print("gibt es schon: \(existing.ref) \(existing.title)")
            exit(0)
        }
        notifyApp()
        print("+ \(item.ref) \(item.title) (\((root as NSString).lastPathComponent))")
        exit(0)
    }

    private static func merge(_ o: Options) -> Never {
        guard o.refs.count >= 1 else { fail("welche Punkte? z. B. Yap merge #ab12 #cd34 --title '…'") }
        guard let title = o.values["title"], !title.isEmpty else { fail("--title fehlt") }
        var problem: String?
        var closed: [OpenItem] = []
        var merged: OpenItem?
        ItemFile.update { items in
            guard let indices = resolve(o.refs, in: items, root: o.root, problem: &problem) else { return }
            let roots = Set(indices.map { items[$0].root })
            guard roots.count == 1, let root = roots.first else {
                problem = "die Punkte gehören zu verschiedenen Projekten"
                return
            }
            let sources = indices.map { items[$0] }
            let kind = kind(o.values["kind"]) ?? (sources.contains { $0.kind == .decision } ? .decision : .todo)
            // The session that wrote them, when it was one: the new item stays with it.
            let sessions = Set(sources.compactMap(\.sessionID))
            var item = OpenItem(kind: kind, title: title, detail: o.values["detail"], root: root)
            if sessions.count == 1, let session = sessions.first {
                item.sessionID = session
                item.sessionTitle = sources.first { $0.sessionID == session }?.sessionTitle
            }
            items.append(item)
            merged = item
            for i in indices {
                items[i].state = .done
                items[i].doneNote = "Zusammengelegt in \(item.ref): \(title)"
                items[i].closed = Date()
                closed.append(items[i])
            }
        }
        if let problem { fail(problem) }
        notifyApp()
        for item in closed { print("✓ \(item.ref) \(item.title)") }
        if let merged { print("+ \(merged.ref) \(merged.title)") }
        exit(0)
    }

    // MARK: Helpers

    /// The open items behind the refs; nil (with the reason) if one is unknown or ambiguous.
    private static func resolve(_ refs: [String], in items: [OpenItem], root: String?, problem: inout String?) -> [Int]? {
        var result: [Int] = []
        for ref in refs {
            let matches = items.indices.filter { items[$0].isOpen && items[$0].ref == ref && (root == nil || items[$0].root == root) }
            if matches.isEmpty { problem = "\(ref): kein offener Punkt"; return nil }
            if matches.count > 1 { problem = "\(ref): mehrdeutig, gib --root <repo> an"; return nil }
            if !result.contains(matches[0]) { result.append(matches[0]) }
        }
        return result
    }

    private static func kind(_ text: String?) -> OpenItem.Kind? {
        switch text?.lowercased() {
        case "todo": .todo
        case "decide", "decision": .decision
        default: nil
        }
    }

    /// The running app shows the change at once.
    private static func notifyApp() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("Fehler: " + message + "\n").utf8))
        exit(1)
    }

    struct Options {
        var refs: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var root: String? { values["root"].map(Paths.root(of:)) }

        init(_ arguments: [String]) {
            let valued: Set<String> = ["root", "note", "title", "detail", "kind", "session-title"]
            var i = 0
            while i < arguments.count {
                let arg = arguments[i]
                if arg.hasPrefix("--") {
                    let name = String(arg.dropFirst(2))
                    if valued.contains(name), i + 1 < arguments.count {
                        values[name] = arguments[i + 1]
                        i += 1
                    } else {
                        flags.insert(name)
                    }
                } else {
                    // "#ab12 #cd34" or "#ab12,#cd34" in one argument counts as several.
                    for part in arg.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }) {
                        refs.append(part.hasPrefix("#") ? String(part) : "#" + part)
                    }
                }
                i += 1
            }
        }
    }
}
