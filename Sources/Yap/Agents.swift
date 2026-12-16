import AppKit
import Combine
import NaturalLanguage

/// A Claude Code session Yap has heard from.
struct Session: Identifiable, Equatable {
    enum State { case working, waiting, done }

    let id: String
    var cwd: String
    var root: String
    var title: String?
    /// The Orca chat it runs in, once confirmed; Yap can message it directly.
    var orca: String?
    /// The Orca chat the hook named. A `claude` started from inside a chat
    /// inherits the chat's id, so it only counts once the chat's last reply
    /// matches this session's (see `confirmOrca`).
    var orcaCandidate: String?
    /// Bundle id of the app it runs in, to bring it forward.
    var app: String?
    var transcript: String?
    /// The language you prompt in; step texts in another one are the agent's notes to itself.
    var language: NLLanguage?
    /// The last reply, to confirm the Orca chat with.
    var lastReply: String?
    /// The Orca bot it is, if it is one: it reads everything, in its own voice.
    var bot: Bot?
    var state: State = .working
    var since = Date()

    var project: String { (root as NSString).lastPathComponent }
}

/// Follows the hook's inbox and keeps the sessions' state: working, waiting
/// for you, done. Each finished reply goes to the reader and the open items.
@MainActor
final class Agents: ObservableObject {
    static let shared = Agents()

    @Published private(set) var sessions: [String: Session] = [:]

    private var source: DispatchSourceFileSystemObject?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var tails: [String: TranscriptTail] = [:]
    /// The session you last prompted; reading along follows it.
    private var followed: String?
    /// Confirmed Orca chats by session id, kept across restarts so answers still reach them.
    private var orcaChats: [String: String] = UserDefaults.standard.dictionary(forKey: "orcaChats") as? [String: String] ?? [:]

    /// The Orca chat a session runs in, if confirmed, even for sessions no longer listed.
    func orcaChat(for id: String) -> String? { sessions[id]?.orca ?? orcaChats[id] }

    /// Confirms the Orca chat now if it isn't yet (before sending answers).
    func ensureOrca(for id: String) async -> String? {
        if let orca = orcaChat(for: id) { return orca }
        guard let session = sessions[id], let candidate = session.orcaCandidate, let reply = session.lastReply else { return nil }
        await confirmOrca(candidate, session: id, reply: reply, attempts: 1)
        return orcaChat(for: id)
    }

    var waiting: [Session] { sessions.values.filter { $0.state == .waiting } }

    /// Running sessions: waiting first, then working, then done; newest first in each.
    var sorted: [Session] {
        func rank(_ state: Session.State) -> Int {
            switch state {
            case .waiting: 0
            case .working: 1
            case .done: 2
            }
        }
        return sessions.values.sorted { rank($0.state) != rank($1.state) ? rank($0.state) < rank($1.state) : $0.since > $1.since }
    }

    /// Developer aid: sessions to show (see `Yap snapshot`).
    func preview(_ sessions: [Session]) {
        self.sessions = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    }

    func start() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: Paths.inbox.path) { fm.createFile(atPath: Paths.inbox.path, contents: nil) }
        // Only what happens from now on counts; an old, long inbox starts over.
        let size = (try? fm.attributesOfItem(atPath: Paths.inbox.path)[.size] as? UInt64) ?? 0
        if size > 2_000_000, let handle = try? FileHandle(forWritingTo: Paths.inbox) {
            try? handle.truncate(atOffset: 0)
            try? handle.close()
            offset = 0
        } else {
            offset = size
        }
        watch()
        // Done sessions fade from the list after a while.
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            MainActor.assumeIsolated {
                let cutoff = Date().addingTimeInterval(-3 * 3600)
                Agents.shared.sessions = Agents.shared.sessions.filter { $0.value.state != .done || $0.value.since > cutoff }
            }
        }
    }

    private func watch() {
        source?.cancel()
        let fd = open(Paths.inbox.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if source.data.contains(.delete) || source.data.contains(.rename) {
                    self.offset = 0
                    self.partial = Data()
                    if !FileManager.default.fileExists(atPath: Paths.inbox.path) {
                        FileManager.default.createFile(atPath: Paths.inbox.path, contents: nil)
                    }
                    self.watch()
                    // What the new file already holds came before the watch.
                    return self.readInbox()
                }
                self.readInbox()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    private func readInbox() {
        guard let file = try? FileHandle(forReadingFrom: Paths.inbox) else { return }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        if size < offset { offset = 0 }
        guard size > offset else { return }
        try? file.seek(toOffset: offset)
        let data = file.readDataToEndOfFile()
        offset += UInt64(data.count)
        partial.append(data)
        while let newline = partial.firstIndex(of: 0x0A) {
            let line = partial[partial.startIndex..<newline]
            partial.removeSubrange(partial.startIndex...newline)
            if let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(event) }
        }
    }

    // MARK: Events

    private func handle(_ event: [String: Any]) {
        guard let name = event["event"] as? String, let id = event["session_id"] as? String else { return }
        var session = sessions[id] ?? Session(id: id, cwd: event["cwd"] as? String ?? "",
                                              root: event["root"] as? String ?? event["cwd"] as? String ?? "")
        session.orcaCandidate = event["orca"] as? String ?? session.orcaCandidate
        if session.orca == nil { session.orca = orcaChats[id] }
        if session.bot == nil { session.bot = Bot.at(session.cwd) }
        session.app = event["app"] as? String ?? session.app
        session.transcript = event["transcript_path"] as? String ?? session.transcript
        if session.title == nil, let prompt = event["prompt"] as? String, !prompt.hasPrefix("Antworten aus Yap") {
            session.title = String(prompt.prefix(60)).replacingOccurrences(of: "\n", with: " ")
        }

        switch name {
        case "SessionStart":
            // New, resumed or cleared: it waits for a prompt. After compaction (mid-turn too) it is where it was.
            if sessions[id] == nil || event["source"] as? String != "compact" { session.state = .done }
        case "UserPromptSubmit":
            session.state = .working
            session.since = Date()
            // A bot runs on its own; reading along stays with the session you prompted.
            if session.bot == nil { followed = id }
            if let prompt = event["prompt"] as? String, !prompt.hasPrefix("Antworten aus Yap"),
               let language = StepFilter.language(of: prompt) {
                session.language = language
            }
            if let delivered = event["delivered"] as? [String] { Items.shared.markDelivered(delivered) }
        case "Notification":
            let type = event["notification_type"] as? String ?? ""
            let message = (event["message"] as? String ?? "").lowercased()
            if type == "permission_prompt" || type == "elicitation_dialog" || message.contains("permission") {
                if session.state != .waiting, Settings.shared.waitSound { NSSound(named: "Tink")?.play() }
                session.state = .waiting
                session.since = Date()
            }
        case "Stop":
            session.state = .done
            session.since = Date()
            tails[id]?.finish()
            tails[id] = nil
        case "SessionEnd":
            sessions[id] = nil
            tails[id]?.finish()
            tails[id] = nil
            return
        default:
            break
        }
        if sessions[id] == nil { Projects.shared.refresh() }
        sessions[id] = session

        if name == "UserPromptSubmit", let path = session.transcript { follow(id, transcript: path) }
        if name == "Stop" {
            let text = event["last_assistant_message"] as? String
            if let text { sessions[id]?.lastReply = text }
            if session.orca == nil, let candidate = session.orcaCandidate, let text {
                Task { await confirmOrca(candidate, session: id, reply: text) }
            }
            finished(session, text: text)
        }
    }

    /// Takes the Orca chat as this session's once Orca's last reply there is
    /// the one this session just gave; then also its title from Orca.
    private func confirmOrca(_ orca: String, session id: String, reply: String, attempts: Int = 6) async {
        func key(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }.prefix(80)) }
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
            guard let chat = await Orca.chat(orca) else { continue }
            guard let last = chat.lastMessage, !key(last).isEmpty, key(last) == key(reply) else { continue }
            sessions[id]?.orca = orca
            // Old chats make room (in no order, a dictionary has none), but never this one or a listed session's.
            if orcaChats.count > 300 {
                let live = orcaChats.filter { sessions[$0.key] != nil }
                orcaChats = Dictionary(uniqueKeysWithValues: orcaChats.prefix(200).map { ($0.key, $0.value) })
                    .merging(live) { kept, _ in kept }
            }
            orcaChats[id] = orca
            UserDefaults.standard.set(orcaChats, forKey: "orcaChats")
            if let title = chat.title { sessions[id]?.title = title }
            return
        }
    }

    /// A reply is complete: read its report and take its items.
    private func finished(_ session: Session, text: String?) {
        guard let text else { return }
        // A bot: its whole reply is read, there's no Yap block to go by.
        if session.bot != nil {
            let (items, closed) = Reply.parse(text).map { Items.shared.take($0, from: session) } ?? ([], [])
            // A bot shows its briefing only in its chat (::orca-visual): Yap opens and keeps it too.
            if let page = Briefing.visualPage(in: text) { Briefing.shared.present(page, session: session) }
            let (spoken, visuals) = Bot.narrated(text, cwd: session.cwd)
            guard !spoken.isEmpty else { return }
            let entry = History.shared.record(spoken, session: session, visuals: visuals)
            guard Settings.shared.announce else { return }
            Reader.shared.announce(spoken, session: session, items: items.map(\.id), closed: closed.map(\.id), history: entry,
                                   visuals: visuals)
            return
        }
        guard let reply = Reply.parse(text) else { return }
        let (items, closed) = Items.shared.take(reply, from: session)
        // A briefing opens, ready to play when you are; the short summary is read as usual.
        if let brief = reply.brief, FileManager.default.fileExists(atPath: brief) {
            Briefing.shared.present(URL(fileURLWithPath: brief), session: session)
        } else if let page = Briefing.visualPage(in: text) {
            // The brief: line forgotten, but the page is in the chat.
            Briefing.shared.present(page, session: session)
        }
        // Kept even when muted: it waits in the menu as unheard.
        // What to show while it speaks: pictures it names, tables from the reply above the block.
        let body = Reply.strip(text)
        let visuals = Visual.linked(reply.shows.compactMap { Visual.resolve($0.target, caption: $0.caption, in: body, range: $0.range) },
                                    textLength: (reply.say as NSString).length)
        // The reply as written, when there is more to it than was said: shown in Yap, no need for the chat.
        let whole = body.isEmpty || body == reply.say ? nil : body
        let entry = reply.say.isEmpty ? nil
            : History.shared.record(reply.say, session: session, headline: reply.title, visuals: visuals, body: whole)
        guard Settings.shared.announce else { return }
        Reader.shared.announce(reply.say, session: session, items: items.map(\.id), closed: closed.map(\.id), history: entry,
                               visuals: visuals, body: whole)
    }

    // MARK: Reading along

    /// Follows the transcript while the turn runs: a waiting session that
    /// moves on works again, and with reading along on, what the agent
    /// writes between its steps is read as it comes.
    private func follow(_ id: String, transcript: String) {
        tails[id]?.finish()
        tails[id] = TranscriptTail(path: transcript) { [weak self] update in
            MainActor.assumeIsolated {
                guard let self, var session = self.sessions[id] else { return }
                if case .interrupted = update {
                    // You stopped the turn (esc, or a declined tool): no Stop event comes, it waits for you.
                    session.state = .done
                    session.since = Date()
                    self.sessions[id] = session
                    self.tails[id]?.finish()
                    self.tails[id] = nil
                    return
                }
                if session.state == .waiting {
                    session.state = .working
                    self.sessions[id] = session
                }
                let mode = Settings.shared.live
                // Bots are read in full, also between their steps; others as reading along is set.
                guard Settings.shared.announce, session.bot != nil || (mode != .off && self.followed == id) else { return }
                switch update {
                case .message(let text):
                    if session.bot != nil, Bot.readable(text).isEmpty { break }
                    if StepFilter.isForYou(text, language: session.language) { Reader.shared.readAlong(text, session: session) }
                case .thinking(let text): if mode == .thinking { Reader.shared.readAlong(text, session: session, thinking: true) }
                case .activity, .interrupted: break
                }
            }
        }
    }
}

/// Follows a Claude Code transcript from its current end. A text the agent
/// writes counts as a step message once something follows it (a tool call,
/// a result); the last one, which ends the turn, never does, since the
/// summary block reads that.
final class TranscriptTail {
    enum Update {
        case message(String)
        case thinking(String)
        /// The file grew, nothing to read.
        case activity
        /// You interrupted the turn; what the agent wrote last is dropped, not read.
        case interrupted
    }

    private let path: String
    private let onUpdate: (Update) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var offset: UInt64
    private var partial = Data()
    private var pending: String?

    /// - Parameter fromStart: read what is there already (the `along` developer check).
    init(path: String, fromStart: Bool = false, onUpdate: @escaping (Update) -> Void) {
        self.path = path
        self.onUpdate = onUpdate
        offset = fromStart ? 0 : (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        if fromStart {
            read()
            return
        }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func finish() {
        source?.cancel()
        source = nil
        pending = nil
    }

    deinit { source?.cancel() }

    func read() {
        guard let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        try? file.seek(toOffset: offset)
        let data = file.readDataToEndOfFile()
        guard !data.isEmpty else { return }
        offset += UInt64(data.count)
        partial.append(data)
        onUpdate(.activity)
        while let newline = partial.firstIndex(of: 0x0A) {
            let line = partial[partial.startIndex..<newline]
            partial.removeSubrange(partial.startIndex...newline)
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  entry["isSidechain"] as? Bool != true else { continue }
            handle(entry)
        }
    }

    private func handle(_ entry: [String: Any]) {
        guard let type = entry["type"] as? String, type == "assistant" || type == "user",
              let message = entry["message"] as? [String: Any] else { return }
        let blocks = message["content"] as? [[String: Any]] ?? []
        if type == "user", blocks.contains(where: { ($0["text"] as? String)?.hasPrefix("[Request interrupted by user") == true }) {
            pending = nil
            return onUpdate(.interrupted)
        }
        // Anything after a text means that text was a step, not the end.
        if let text = pending {
            pending = nil
            onUpdate(.message(text))
        }
        guard type == "assistant" else { return }
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !text.contains("<yap>"), !text.contains("Yappy out") { pending = text }
            case "thinking":
                let text = (block["thinking"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { onUpdate(.thinking(text)) }
            default:
                if let text = pending {
                    pending = nil
                    onUpdate(.message(text))
                }
            }
        }
    }
}

/// Tells the step texts meant for you ("Ich prüfe jetzt die Tests.") from the agent's
/// notes to itself ("Now check the config.").
enum StepFilter {
    static func language(of text: String) -> NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence > 0.6 else { return nil }
        return language
    }

    static func isForYou(_ text: String, language: NLLanguage?) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).count
        // In another language than you write in: a note to itself.
        if let language, words >= 4, let own = Self.language(of: text), own != language { return false }
        // Typical English notes to itself ("Now the config.", "Let me check …").
        let notes = #"^(now|next|let me|let's|i'll|i will|i need|i should|okay|ok|good|great|hmm|wait|actually|perfect|alright)\b"#
        return text.range(of: notes, options: [.regularExpression, .caseInsensitive]) == nil
    }
}
