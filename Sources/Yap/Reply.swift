import Foundation

/// What an agent's reply carries for Yap: the spoken report, the things it
/// leaves open for the user, and the earlier ones it closed.
///
///     <yap>
///     title: <what it is about, a few words>
///     say: <spoken report>
///     show: <picture path or URL, or "table 2"> :: <what it shows>
///     say: <the part spoken while it is shown>
///     decide: <question> :: <options and recommendation>
///     todo: <what to do> :: <why, where, how>
///     done: #ab12 :: <what was done>
///     </yap>
///
/// Every entry but brief: may run over several lines. Replies written for Yappy (`Yappy: … Yappy out` and `Yappy todo:` lines)
/// are understood too, so projects with the old instructions keep working.
struct Reply {
    struct Item {
        var kind: OpenItem.Kind
        var title: String
        var detail: String?
    }

    struct Done {
        /// "#ab12", when the agent knew the item's handle.
        var ref: String?
        var title: String
        var note: String?
    }

    var say = ""
    /// A few words naming the reply, for the lists of what Yap was told.
    var title: String?
    /// What to show while a say: line is spoken, as the agent wrote it; `range` is that line in `say`.
    var shows: [(target: String, caption: String?, range: NSRange)] = []
    /// A narrated briefing page (the yap-briefing skill): Yap opens it and reads its steps.
    var brief: String?
    var items: [Item] = []
    var done: [Done] = []

    var isEmpty: Bool { say.isEmpty && brief == nil && items.isEmpty && done.isEmpty }

    /// Yappy's report: from "Yappy:" to "Yappy out", over as many lines as it takes; without
    /// the closing words, to the end of its line.
    private static let legacySay = #"(?m)^[ \t>*_\-]*Yappy:\s*([\s\S]*?Yappy out|.*$)"#

    /// The reply's text without the block (a bot's reply is read whole).
    static func strip(_ text: String) -> String {
        var text = text
        if let block = text.range(of: #"(?m)^[ \t]*<yap>[ \t]*$[\s\S]*?(^[ \t]*</yap>[ \t]*$|\z)"#, options: .regularExpression) {
            text.removeSubrange(block)
        }
        text = text.replacingOccurrences(of: legacySay, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^[ \t>*_\-]*Yappy (todo|decide|done):.*$"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parse(_ text: String) -> Reply? {
        if let reply = block(in: text), !reply.isEmpty { return reply }
        if let reply = legacy(in: text), !reply.isEmpty { return reply }
        return nil
    }

    // MARK: Yap block

    private static func block(in text: String) -> Reply? {
        // The last block counts, and only a tag on a line of its own: a reply
        // may mention or quote the format in its text.
        guard let start = text.range(of: #"(?m)^[ \t]*<yap>[ \t]*$"#, options: [.regularExpression, .backwards])
        else { return nil }
        let rest = text[start.upperBound...]
        let body = rest.range(of: #"(?m)^[ \t]*</yap>[ \t]*$"#, options: .regularExpression).map { rest[..<$0.lowerBound] } ?? rest

        var reply = Reply()
        var key: String?
        var value = ""
        // With pictures to show, each say: line is a paragraph of its own (a pause, a place to show it).
        let joiner = body.range(of: #"(?im)^[ \t]*show[ \t]*:"#, options: .regularExpression) != nil ? "\n\n" : " "
        var pending: (target: String, caption: String?)?
        var lastPiece: NSRange?
        func flush() {
            defer { key = nil; value = "" }
            guard let key else { return }
            let line = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }
            switch key {
            case "say":
                if !reply.say.isEmpty { reply.say += joiner }
                let piece = NSRange(location: (reply.say as NSString).length, length: (line as NSString).length)
                reply.say += line
                lastPiece = piece
                if let show = pending {
                    reply.shows.append((show.target, show.caption, piece))
                    pending = nil
                }
            case "show":
                let (target, caption) = split(line)
                if !target.isEmpty { pending = (target, caption) }
            case "decide", "todo":
                let (title, detail) = split(line)
                if !title.isEmpty { reply.items.append(Item(kind: key == "todo" ? .todo : .decision, title: title, detail: detail)) }
            case "done": reply.done.append(done(line))
            case "brief": reply.brief = line
            case "title": reply.title = clean(line)
            default: break
            }
        }
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let match = line.range(of: #"^(title|say|show|decide|todo|done|brief)\s*:"#, options: [.regularExpression, .caseInsensitive]) {
                flush()
                key = String(line[match].dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                value = String(line[match.upperBound...])
            } else if key != nil, key != "brief", key != "title", key != "show" {
                // An entry that runs on: the next lines belong to it (a path doesn't run on).
                value += " " + line
            }
        }
        flush()
        // Shown after the last say: line: with that line.
        if let show = pending, let lastPiece { reply.shows.append((show.target, show.caption, lastPiece)) }
        return reply
    }

    // MARK: Yappy's format

    private static func legacy(in text: String) -> Reply? {
        var reply = Reply()
        if let say = text.range(of: legacySay, options: .regularExpression) {
            reply.say = String(text[say])
                .replacingOccurrences(of: #"^[ \t>*_\-]*Yappy:\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*Yappy out\s*$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pattern = try! NSRegularExpression(pattern: #"(?m)^[ \t>*_\-]*Yappy\s+(todo|decide|done)\s*:[ \t]*(.+)$"#,
                                               options: .caseInsensitive)
        let ns = text as NSString
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: match.range(at: 1)).lowercased()
            let line = ns.substring(with: match.range(at: 2))
            if word == "done" {
                reply.done.append(done(line))
            } else {
                let (title, detail) = split(line)
                if !title.isEmpty { reply.items.append(Item(kind: word == "todo" ? .todo : .decision, title: title, detail: detail)) }
            }
        }
        return reply
    }

    // MARK: Helpers

    private static func split(_ line: String) -> (String, String?) {
        let parts = line.components(separatedBy: "::")
        let title = clean(parts[0])
        let detail = clean(parts.dropFirst().joined(separator: "::"))
        return (title, detail.isEmpty ? nil : detail)
    }

    private static func done(_ line: String) -> Done {
        let (title, note) = split(line)
        if let ref = title.range(of: #"^#[0-9a-f]{4}\b"#, options: [.regularExpression, .caseInsensitive]) {
            return Done(ref: title[ref].lowercased(), title: clean(String(title[ref.upperBound...])), note: note)
        }
        return Done(ref: nil, title: title, note: note)
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "*_`"))
            .trimmingCharacters(in: .whitespaces)
    }
}
