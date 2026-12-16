import Foundation

/// `Yap hook`: run by Claude Code at a session's start, at each prompt, when
/// it waits for you and when it stops. It hands the event to the app through
/// the inbox file and answers right away; it never blocks the agent.
///
/// At a session's start (and after compaction) it gives the agent Yap's
/// instructions and the project's open items, so nothing has to live in a
/// CLAUDE.md. At each prompt it adds the answers you gave in Yap that the
/// session hasn't got yet.
enum Hook {
    static let marker = "# yap"
    static let events = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "SessionEnd"]

    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let payload = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let name = payload["hook_event_name"] as? String else { exit(0) }
        let env = ProcessInfo.processInfo.environment
        // A fork run by `Yap check`: not a session of yours, nothing to record or read aloud.
        if env["YAP_CHECK"] != nil { exit(0) }
        let cwd = payload["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        let root = Paths.root(of: cwd)
        let session = payload["session_id"] as? String

        var event: [String: Any] = ["event": name, "cwd": cwd, "root": root, "at": Date().timeIntervalSince1970]
        for key in ["session_id", "transcript_path", "source", "notification_type", "message", "last_assistant_message"] {
            if let value = payload[key] as? String { event[key] = value }
        }
        if let prompt = payload["prompt"] as? String { event["prompt"] = String(prompt.prefix(300)) }
        // Where the session runs: an Orca chat (Yap can message it), or the app to bring forward.
        if env["CLAUDE_CODE_ENTRYPOINT"] == "orca", let id = env["ORCA_AGENT_SESSION_ID"] { event["orca"] = id }
        if let app = env["__CFBundleIdentifier"] { event["app"] = app }

        var context: String?
        // An Orca bot's replies go to its chat: no Yap block there, Yap reads them whole.
        let bot = Bot.at(cwd) != nil
        if bot { event["bot"] = true }
        switch name {
        case "SessionStart" where !bot:
            context = instructions + openItemsContext(root: root)
        case "UserPromptSubmit":
            let (text, ids) = pendingAnswers(root: root, session: session)
            if let text {
                context = text
                // Marked here, so they come once even when the app isn't running; the event lets the app show it.
                ItemFile.update { items in
                    for i in items.indices where ids.contains(items[i].id.uuidString) { items[i].delivered = true }
                }
                event["delivered"] = ids
            }
            // A bot session started before this rule still has the instructions: take them back.
            if bot { context = [context, noBlock].compactMap { $0 }.joined(separator: "\n\n") }
            if !bot, let prompt = payload["prompt"] as? String, let ask = PageAsk(prompt) {
                context = [context, ask == .show ? showMe : explain].compactMap { $0 }.joined(separator: "\n\n")
            }
        default: break
        }

        append(event)
        if let context {
            let output = ["hookSpecificOutput": ["hookEventName": name, "additionalContext": context]]
            if let data = try? JSONSerialization.data(withJSONObject: output) {
                FileHandle.standardOutput.write(data)
            }
        }
        exit(0)
    }

    private static func append(_ event: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: event) else { return }
        data.append(0x0A)
        let fd = open(Paths.inbox.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        close(fd)
    }

    // MARK: What the agent gets

    static let instructions = """
        ## Spoken summary (Yap)

        The user listens to your replies through Yap, which reads them aloud and shows what you leave open. \
        End every reply to the user with exactly one Yap block, as the very last thing:

        <yap>
        title: <what this reply is about, three to six words>
        say: <spoken report>
        decide: <the question, under ten words> :: <the options with their trade-offs, and your recommendation>
        todo: <what the user has to do, under ten words> :: <more info: why, where, how>
        done: <#ref> :: <what you did, one sentence>
        </yap>

        say: the user often hasn't read along, so it has to stand on its own. In this order: the task in one \
        sentence; what was done, found out or decided and why, no details; what the user needs to know (warnings, \
        anything broken, risky, untested or skipped); last, the questions the user still has to answer. Plain speech \
        in the user's language: no Markdown, code, file paths, long identifiers or emojis. No length limit; it may \
        run over several lines.

        decide: and todo: one line per decision the user has to make and per thing the user has to do; none when \
        nothing is open. Items already in the open list below stay open on their own: don't list them again. \
        The part after :: is shown on request, so make it enough to decide or act without scrolling back.

        show: optional, a line of its own right before a say: line: what Yap shows in the notch while that \
        say: line is spoken. An absolute path to a picture or PDF (a screenshot, a chart), an image URL, or \
        "table 2" for the second table of your reply above the block; after :: what it shows. Use it when a \
        picture or table says it better than words, split say: into several lines around it, and refer to it in \
        that line ("wie in der Tabelle zu sehen …", "hier im Screenshot …"), naming only what matters in it. \
        Lists in say: as you would say them ("zwei Dinge: erstens …, und zweitens …").

        For a flow, an order of events or a before/after that a small picture explains better, show: can draw \
        one, a few words per part: "flow A -> B -> C", "seq Browser > Server: Passwort; Server > Browser: \
        Token", or "vs Vorher: … | Nachher: …". Then "show: step 2" before the say: line about the second part, \
        and so on: one part per say: line, as many parts as lines. Only when it really helps, at most one per reply, up to six parts.

        Yap also shows what your reply holds, so the user needn't open the chat: files you name by path (write \
        them absolute) become buttons that open them, quoted drafts and code blocks fold out to copy, tables \
        show as tables. Put a text meant for the user to send or paste in a quote block.

        title: names the reply in Yap's list of what you told the user, in the user's language: the topic, not \
        "Zusammenfassung" or "Fertig".

        brief: only with the yap-briefing or yap-tour skill, the absolute path of the page.

        done: one line per open item (see the list below, by its #ref) that is now finished or answered and acted on.

        The user answers in Yap; the answers come to you as a message starting with "Antworten aus Yap" or as \
        context with their next prompt. Mid-turn messages need no block. The block doubles as a canary: if it is \
        missing, the user knows these instructions are lost.
        """

    /// Yap's code words, "Yap" together with one of them, in any order. "Yap, zeig mir …" / "show me … yap" /
    /// "führ mich durch …" / "walk me through" / "tour": always a page (a tour for a repo or feature).
    /// "Yap, erklär mir …" / "explain … yap": a page only if a picture clearly helps.
    /// "zeig" and "show" count only with "mir" / "me" ("mal", "uns", "us"): a prompt about Yap itself
    /// ("in Yap, show the count") is no request for a page.
    enum PageAsk {
        case show, explain

        init?(_ prompt: String) {
            if prompt.hasPrefix("Antworten aus Yap") { return nil }
            let options: NSString.CompareOptions = [.regularExpression, .caseInsensitive]
            guard prompt.range(of: #"\byap\b"#, options: options) != nil else { return nil }
            if prompt.range(of: #"\b(zeig(e|st)?\s+(es\s+)?(mir|uns|mal)|show\s+(me|us)|tour|führ mich durch|fuehr mich durch|walk me through)\b"#, options: options) != nil {
                self = .show
            } else if prompt.range(of: #"\b(erkl(ä|ae)r(e|en|st)?|explain)\b"#, options: options) != nil {
                self = .explain
            } else {
                return nil
            }
        }
    }

    private static let noBlock = """
        You are an Orca bot: don't end your replies with a <yap> block (ignore earlier instructions to). \
        Yap reads your whole reply aloud as it is.
        """

    private static let showMe = """
        The user said Yap's code word ("Yap" with "zeig mir" / "show me" / "führ mich durch" / "tour"): answer this \
        request with a narrated page built by a subagent, even if words would do. For a whole repo, a module, a \
        feature or a function/flow in code use the yap-tour skill; for anything else (a report, what was done, \
        numbers, a concept) the yap-briefing skill.
        """

    private static let explain = """
        The user asked Yap to explain ("Yap" with "erklär mir" / "explain"): decide whether a picture would \
        clearly help (how data moves through a system, an order of events, how parts relate, a before/after, \
        numbers to compare). If so, answer with a narrated page built by a subagent: the yap-tour skill for a \
        repo, module, feature or code flow, else the yap-briefing skill. If not, explain in words.
        """

    private static func openItemsContext(root: String) -> String {
        let open = ItemFile.load().filter { $0.root == root && ($0.isOpen || ($0.state == .answered && !$0.delivered)) }
        guard !open.isEmpty else { return "\n\nNo open items in this project." }
        let lines = open.map { item in
            var line = "- \(item.ref) \(item.kind == .todo ? "todo" : "decide"): \(item.title)"
            if let answer = item.answer, item.state == .answered { line += " (answered: \(answer))" }
            return line
        }
        return "\n\nOpen items in this project (report finished ones with done: and their #ref):\n"
            + lines.joined(separator: "\n")
    }

    /// Answers given in Yap for this session (or its project, when the session
    /// isn't known) that haven't reached it yet.
    private static func pendingAnswers(root: String, session: String?) -> (String?, [String]) {
        let pending = ItemFile.load().filter {
            $0.state == .answered && !$0.delivered && $0.root == root && ($0.sessionID == nil || $0.sessionID == session)
        }
        guard !pending.isEmpty else { return (nil, []) }
        let comments = pending.compactMap(\.comment).joined(separator: "\n")
        return (AnswerText.compose(pending, comment: comments), pending.map(\.id.uuidString))
    }
}

/// The message that brings your answers to the agent.
enum AnswerText {
    static func compose(_ items: [OpenItem], comment: String?) -> String {
        var lines = ["Antworten aus Yap:"]
        for item in items {
            if item.kind == .decision {
                lines.append("- \(item.ref) \(item.title) → \(item.answer ?? "")")
            } else {
                lines.append("- \(item.ref) \(item.title) → erledigt")
            }
        }
        if let comment = comment?.trimmingCharacters(in: .whitespacesAndNewlines), !comment.isEmpty {
            lines.append(items.isEmpty ? comment : "\nDazu: \(comment)")
            if items.isEmpty { lines.removeFirst() }
        }
        return lines.joined(separator: "\n")
    }
}
