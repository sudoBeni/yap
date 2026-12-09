import AppKit

/// The open items, as the island shows them, and what you do with them:
/// answer a decision, tick off a todo, send your answers to the session.
@MainActor
final class Items: ObservableObject {
    static let shared = Items()

    @Published private(set) var all: [OpenItem] = ItemFile.load()
    /// Drafts per session (or project): your extra comment, until sent.
    @Published var comments: [String: String] = [:]
    @Published private(set) var sending: Set<String> = []
    /// A short note after sending, per session key.
    @Published private(set) var sent: [String: String] = [:]

    var open: [OpenItem] { all.filter(\.isOpen) }

    func item(_ id: UUID) -> OpenItem? { all.first { $0.id == id } }

    /// Open items grouped by project, the projects with the newest item first.
    var byProject: [(root: String, items: [OpenItem])] {
        Dictionary(grouping: open, by: \.root)
            .map { ($0.key, $0.value.sorted { $0.created < $1.created }) }
            .sorted { ($0.items.last?.created ?? .distantPast) > ($1.items.last?.created ?? .distantPast) }
    }

    func reload() { reloadKeepingDrafts() }

    /// Reloads (after a change from outside, or when a view opens), keeping answers typed but not saved yet.
    func reloadKeepingDrafts() {
        guard !previewing else { return }
        let drafts = self.drafts
        all = ItemFile.load().map { item in
            var item = item
            if item.isOpen, item.answer == nil, let draft = drafts[item.id] { item.answer = draft }
            return item
        }
    }

    /// Developer aid: items to show instead of the saved ones (see `Yap snapshot`).
    func preview(_ items: [OpenItem]) {
        all = items
        previewing = true
    }
    private(set) var previewing = false

    /// Every write also saves the answers being typed, so ticking off or answering one item never
    /// loses what you wrote for another.
    private func update(_ change: (inout [OpenItem]) -> Void) {
        let drafts = self.drafts
        all = ItemFile.update { items in
            for i in items.indices where items[i].isOpen {
                if let draft = drafts[items[i].id] { items[i].answer = draft }
            }
            change(&items)
        }
    }

    /// Answers typed for open items, not saved yet.
    private var drafts: [UUID: String] {
        Dictionary(all.filter(\.isOpen).compactMap { item in item.answer.map { (item.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: From replies

    /// Takes a reply's items (reusing ones already open with the same text)
    /// and closes the ones it reports done. Returns both, for the island.
    func take(_ reply: Reply, from session: Session) -> (items: [OpenItem], closed: [OpenItem]) {
        var shown: [UUID] = []
        var closed: [UUID] = []
        update { items in
            for new in reply.items {
                let key = Self.key(new.title)
                if let i = items.firstIndex(where: { $0.isOpen && $0.root == session.root && Self.key($0.title) == key }) {
                    if let detail = new.detail { items[i].detail = detail }
                    shown.append(items[i].id)
                } else {
                    let item = OpenItem(kind: new.kind, title: new.title, detail: new.detail, root: session.root,
                                        sessionID: session.id, sessionTitle: session.title)
                    items.append(item)
                    shown.append(item.id)
                }
            }
            for done in reply.done {
                let match = items.firstIndex { item in
                    item.state != .done && item.root == session.root
                        && (done.ref.map { $0 == item.ref } ?? false || Self.key(item.title) == Self.key(done.title))
                }
                guard let i = match else { continue }
                items[i].state = .done
                items[i].doneNote = done.note
                items[i].closed = Date()
                closed.append(items[i].id)
            }
        }
        return (shown.compactMap(item), closed.compactMap(item))
    }

    private static func key(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Your actions

    func setAnswer(_ id: UUID, _ answer: String) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].answer = answer   // typed often; saved when sent or on leaving the field
    }

    func saveDrafts() {
        let drafts = all.filter { $0.isOpen && $0.answer != nil }
        guard !drafts.isEmpty else { return }
        update { items in
            for draft in drafts {
                if let i = items.firstIndex(where: { $0.id == draft.id }) { items[i].answer = draft.answer }
            }
        }
    }

    func toggleDone(_ id: UUID) {
        update { items in
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            if items[i].state == .done {
                items[i].state = .open
                items[i].closed = nil
            } else {
                items[i].state = .done
                items[i].closed = Date()
                items[i].doneNote = "Von dir abgehakt"
            }
        }
    }

    func dismiss(_ id: UUID) {
        update { $0.removeAll { $0.id == id } }
    }

    func markDelivered(_ ids: [String]) {
        let set = Set(ids)
        update { items in
            for i in items.indices where set.contains(items[i].id.uuidString) { items[i].delivered = true }
        }
    }

    /// Where answers for these items go: the session that raised them, else the project.
    static func key(for items: [OpenItem], root: String) -> String {
        items.first?.sessionID ?? root
    }

    /// The decisions you answered among these items.
    func answered(_ ids: [UUID]) -> [OpenItem] {
        ids.compactMap(item).filter {
            $0.isOpen && $0.kind == .decision && !($0.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Sends your answers and comment to the session. An Orca chat gets them
    /// right away (queued behind its turn if it is busy); any other session
    /// gets them with your next prompt there, and they're on the clipboard.
    func send(_ ids: [UUID], key: String, session: Session?, quiet: Bool = false) {
        let answers = answered(ids)
        let comment = comments[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !answers.isEmpty || !comment.isEmpty else { return }
        let text = AnswerText.compose(answers, comment: comment)
        let sessionID = session?.id ?? answers.first?.sessionID ?? key
        update { items in
            for answer in answers {
                guard let i = items.firstIndex(where: { $0.id == answer.id }) else { continue }
                items[i].answer = answer.answer
                items[i].state = .answered
                items[i].closed = Date()
                // Delivered with your next prompt, unless Orca takes it now (below).
                items[i].delivered = false
            }
        }
        comments[key] = nil
        sending.insert(key)
        Task {
            var delivered = false
            if let orca = await Agents.shared.ensureOrca(for: sessionID) { delivered = await Orca.send(text, to: orca) }
            sending.remove(key)
            if delivered {
                markDelivered(answers.map(\.id.uuidString))
                note(key, "An die Session geschickt")
            } else if quiet {
                note(key, "Kommt mit deinem nächsten Prompt in dieser Session mit")
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                Orca.activate(bundleID: session?.app)
                note(key, comment.isEmpty
                     ? "Kommt mit deinem nächsten Prompt mit"
                     : "In der Zwischenablage, Antworten kommen mit dem nächsten Prompt mit")
            }
        }
    }

    /// Everything you answered or wrote, across all sessions: who gets what.
    var pending: [(key: String, ids: [UUID], answers: Int, comment: Bool)] {
        var order: [String] = []
        var groups: [String: [UUID]] = [:]
        for item in open {
            let key = item.sessionID ?? item.root
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item.id)
        }
        return order.compactMap { key in
            let ids = groups[key]!
            let answers = answered(ids).count
            let comment = !(comments[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
            return answers > 0 || comment ? (key, ids, answers, comment) : nil
        }
    }

    /// Sends all answers at once, each to the session that asked. Orca chats get theirs now; other
    /// sessions with your next prompt there (no clipboard: it would only hold the last one).
    func sendAll() {
        for part in pending where !sending.contains(part.key) {
            send(part.ids, key: part.key, session: Agents.shared.sessions[part.key], quiet: true)
        }
    }

    /// Steers the running turn of an Orca chat with a message, from reading along.
    func intervene(_ text: String, session: Session) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let orca = session.orca else { return }
        sending.insert(session.id)
        Task {
            let ok = await Orca.send(text, to: orca, now: true)
            sending.remove(session.id)
            note(session.id, ok ? "Eingegriffen" : "Ging nicht: Orca hat nicht geantwortet")
        }
    }

    private func note(_ key: String, _ text: String) {
        sent[key] = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.sent[key] == text { self?.sent[key] = nil }
        }
    }
}
