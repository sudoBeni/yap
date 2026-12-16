import AppKit
import SwiftUI

// MARK: - Reading

/// Projects that have something to say while another one is being read: one chip each,
/// in its color, with how many; a click hears that project now.
struct InboxStrip: View {
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        HStack(spacing: 6) {
            Text("Wartet").font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(reader.waiting) { group in
                        ProjectChip(group: group) { reader.hear(group.id) }
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
            }
            .scrollIndicators(.never)
        }
    }
}

struct ProjectChip: View {
    let group: Reader.Waiting
    let action: () -> Void

    var body: some View {
        Hover { hovering in
            Button(action: action) {
                HStack(spacing: 6) {
                    ProjectIcon(root: group.session?.root ?? group.id, bot: group.session?.bot, size: 15)
                    Text(group.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if group.readings.count > 1 {
                        Text("\(group.readings.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.project(group.id).opacity(hovering ? 0.28 : 0.16), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.project(group.id).opacity(0.35), lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Jetzt vorlesen")
        }
    }
}

/// The island while reading: where it comes from, the text with the spoken
/// sentence and word, the controls, and for a summary its open items.
struct ReadingView: View {
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // The controls sit beside the notch; here only how far it has come.
            if Self.hasControls { ReadingProgress().padding(.horizontal, -4).padding(.bottom, -6) }
            header
            if !reader.waiting.isEmpty { InboxStrip() }
            if let message = reader.message { Notice(text: message) }
            if Self.hasControls {
                // In focus mode the word keeps its spot: what it points at goes under it.
                let focus = Settings.shared.focusMode && reader.isActive
                if !focus, let visual = reader.visual { stage(visual) }
                if focus {
                    FocusReading(width: Island.readingWidth - 36).frame(maxWidth: .infinity)
                    if let visual = reader.visual { stage(visual) }
                } else {
                    ReadingPreview()
                }
            }
            if let reading = reader.current, reading.body != nil || !reading.attachments.isEmpty {
                AttachmentsBar(attachments: reading.attachments, body: reading.body)
                    .id(reading.historyID?.uuidString ?? reading.text)
            }
            if let reading = reader.current {
                if reading.kind == .summary, !(reading.items.isEmpty && reading.closed.isEmpty) {
                    ReadingItemsCard(reading: reading)
                } else if case .along = reading.kind, let session = reading.session, session.orca != nil {
                    InterveneField(session: session)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .frame(width: Island.readingWidth)
        .animation(.easeInOut(duration: 0.28), value: reader.visual?.id)
    }

    private func stage(_ visual: Visual) -> some View {
        VisualStage(visual: visual)
            .id(visual.id)
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
    }

    /// Something is read (or was, to the end): the text shows, the controls beside the notch.
    @MainActor static var hasControls: Bool {
        let reader = Reader.shared
        return reader.current != nil && !reader.chunkText.isEmpty && (reader.isActive || reader.isFinished)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let bot = reader.current?.session?.bot {
                BotAvatar(bot: bot, size: 28)
            } else if let session = reader.current?.session {
                ProjectIcon(root: session.root, size: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
            }
            Spacer()
            if !reader.queue.isEmpty {
                Text("+\(reader.queue.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
                    .help(reader.queue.count == 1 ? "Noch eine Ansage wartet" : "\(reader.queue.count) Ansagen warten")
            }
            if let session = reader.current?.session, session.app != nil {
                Button { Orca.reveal(session) } label: {
                    Image(systemName: "arrow.up.forward")
                }
                .buttonStyle(QuietButtonStyle())
                .help("Zur Session")
            }
            Button { reader.stop() } label: { Image(systemName: "xmark") }
                .buttonStyle(QuietButtonStyle())
                .help("Schliessen (esc)")
        }
    }

    private var title: String {
        guard let reading = reader.current else { return "Yap" }
        if let bot = reading.session?.bot { return bot.name }
        switch reading.kind {
        case .summary: return reader.isFinished ? "Fertig" : "Zusammenfassung"
        case .along(let thinking): return thinking ? "Denkt nach" : "Liest mit"
        case .selection: return reader.isLoading ? "Stimme lädt …" : "Markierter Text"
        case .briefing: return "Briefing"
        }
    }

    private var titleColor: Color {
        if case .along = reader.current?.kind { return .white.opacity(0.6) }
        return .accent
    }

    private var subtitle: String? {
        guard let session = reader.current?.session else { return nil }
        // The project first and plain, so you know at once whose turn it is.
        if session.bot != nil { return session.title.map { "Bot · \($0)" } ?? "Bot" }
        let name = Projects.shared.look(session.root, fallbackName: session.project).name
        return session.title.map { "\(name) · \($0)" } ?? name
    }
}

/// How far the reading has come, a thin line under the notch.
struct ReadingProgress: View {
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1))
                Capsule().fill(Color.accent).frame(width: max(geometry.size.width * reader.progress, 3))
            }
        }
        .frame(height: 3)
    }
}

/// The reading's controls, beside the notch: back, play and forward on the left,
/// focus and the speed on the right.
enum NotchControls {
    struct Left: View {
        @ObservedObject private var reader = Reader.shared

        var body: some View {
            HStack(spacing: 2) {
                NotchControls.icon("backward.fill", help: "Satz zurück (⌥⇧←)") { reader.previousSentence() }
                Button { reader.togglePause() } label: {
                    Image(systemName: reader.isFinished ? "arrow.counterclockwise"
                          : reader.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 24, height: 24)
                        .background(Color.accent, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(reader.isFinished ? "Nochmal hören" : reader.isPaused ? "Weiter (⌥⇧Leertaste)" : "Pause (⌥⇧Leertaste)")
                NotchControls.icon("forward.fill", help: "Nächster Satz (⌥⇧→)") { reader.nextSentence() }
                if !reader.queue.isEmpty && reader.isActive {
                    NotchControls.icon("forward.end.fill", help: "Überspringen, zur nächsten Ansage") { reader.skip() }
                }
            }
        }
    }

    struct Right: View {
        @ObservedObject private var reader = Reader.shared

        var body: some View {
            HStack(spacing: 4) {
                FocusToggle(compact: true)
                HStack(spacing: 0) {
                    NotchControls.icon("minus", help: "Langsamer (⌥⇧↓)", size: 8) { reader.changeSpeed(by: -0.1) }
                    Text(reader.speed.formatted(.number.precision(.fractionLength(1...2))) + "×")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .frame(minWidth: 32)
                    NotchControls.icon("plus", help: "Schneller (⌥⇧↑)", size: 8) { reader.changeSpeed(by: 0.1) }
                }
                .background(Color.surface, in: Capsule())
            }
        }
    }

    static func icon(_ symbol: String, help: String, size: CGFloat = 9, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .help(help)
    }
}

private struct Notice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.waiting)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.waiting.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// While reading along an Orca chat: a line to step in, sent into the running turn.
private struct InterveneField: View {
    let session: Session
    @ObservedObject private var items = Items.shared
    @State private var text = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField("Eingreifen …", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.surface, in: Capsule())
                .onSubmit(send)
                .onTapGesture { Island.shared.focus() }
            if items.sending.contains(session.id) {
                ProgressView().controlSize(.small)
            } else if let note = items.sent[session.id] {
                Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            } else {
                Button("Senden", action: send).buttonStyle(QuietButtonStyle(prominent: true))
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func send() {
        items.intervene(text, session: session)
        text = ""
    }
}

// MARK: - Open items

/// What a summary leaves open, set apart so you see at once what it asks of you,
/// with the answers right there.
struct ReadingItemsCard: View {
    let reading: Reader.Reading
    var title = true
    @ObservedObject private var items = Items.shared

    var body: some View {
        let open = reading.items.compactMap(items.item).filter(\.isOpen)
        let decisions = open.filter { $0.kind == .decision }.count
        VStack(alignment: .leading, spacing: 12) {
            if title {
                HStack(spacing: 7) {
                    Image(systemName: decisions > 0 ? "questionmark.bubble.fill" : "checklist")
                        .font(.system(size: 12))
                        .foregroundStyle(decisions > 0 ? Color.waiting : .white.opacity(0.6))
                    Text(heading(decisions: decisions, todos: open.count - decisions))
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let name = reading.projectName {
                        Text(name).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                    }
                }
            }
            ItemsPanel(ids: reading.items, closed: reading.closed, session: reading.session,
                       root: reading.session?.root ?? "")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(decisions > 0 ? Color.waiting.opacity(0.07) : Color.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(decisions > 0 ? Color.waiting.opacity(0.25) : Color.white.opacity(0.06), lineWidth: 1))
    }

    private func heading(decisions: Int, todos: Int) -> String {
        var parts: [String] = []
        if decisions > 0 { parts.append(decisions == 1 ? "1 Frage an dich" : "\(decisions) Fragen an dich") }
        if todos > 0 { parts.append(todos == 1 ? "1 Todo" : "\(todos) Todos") }
        return parts.isEmpty ? "Erledigt" : parts.joined(separator: " · ")
    }
}

/// Decisions to answer and todos to tick off, a line for anything else you
/// want to say, and one button that sends it all to the session.
struct ItemsPanel: View {
    let ids: [UUID]
    var closed: [UUID] = []
    let session: Session?
    let root: String
    @ObservedObject private var items = Items.shared

    private var key: String { session?.id ?? Items.key(for: ids.compactMap(items.item), root: root) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let done = closed.compactMap(items.item)
            if !done.isEmpty {
                ForEach(done) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.system(size: 12)).strikethrough(color: .white.opacity(0.3))
                                .foregroundStyle(.white.opacity(0.55))
                            if let note = item.doneNote {
                                Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                            }
                        }
                    }
                }
            }
            ForEach(ids.compactMap(items.item)) { item in
                ItemRow(item: item)
            }
            if ids.contains(where: { items.item($0)?.isOpen == true }) || items.comments[key] != nil {
                composer
            }
        }
    }

    private var composer: some View {
        let answers = items.answered(ids)
        let comment = items.comments[key] ?? ""
        let ready = !answers.isEmpty || !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("Noch etwas dazu …", text: Binding(get: { items.comments[key] ?? "" },
                                                        set: { items.comments[key] = $0 }),
                      axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture { Island.shared.focus() }
            if items.sending.contains(key) {
                ProgressView().controlSize(.small).frame(height: 28)
            } else if let note = items.sent[key] {
                Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).frame(maxWidth: 150)
            } else {
                Button { items.send(ids, key: key, session: session ?? Agents.shared.sessions[key]) } label: {
                    Label(answers.count > 1 ? "\(answers.count) senden" : "Senden", systemImage: "arrow.up")
                }
                .buttonStyle(QuietButtonStyle(prominent: ready))
                .disabled(!ready)
                .help(session?.orca != nil || Agents.shared.sessions[key]?.orca != nil
                      ? "Direkt an den Orca-Chat; ist er beschäftigt, wartet die Nachricht hinter seinem Schritt"
                      : "Kommt mit deinem nächsten Prompt in dieser Session mit, und liegt in der Zwischenablage")
            }
        }
    }
}

private struct ItemRow: View {
    let item: OpenItem
    @ObservedObject private var items = Items.shared
    @State private var showsDetail = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            marker
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.isOpen ? .white : .white.opacity(0.5))
                        .strikethrough(item.state == .done, color: .white.opacity(0.3))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if item.detail != nil {
                        Button { withAnimation(.easeOut(duration: 0.18)) { showsDetail.toggle() } } label: {
                            Image(systemName: showsDetail ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white.opacity(0.4))
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showsDetail ? "Weniger" : "Mehr dazu")
                    }
                    Button { items.dismiss(item.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.25))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Verwerfen")
                }
                if showsDetail, let detail = item.detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if item.kind == .decision {
                    if item.isOpen {
                        TextField("Deine Antwort …", text: Binding(get: { items.item(item.id)?.answer ?? "" },
                                                                   set: { items.setAnswer(item.id, $0) }),
                                  axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onTapGesture { Island.shared.focus() }
                    } else if let answer = item.answer {
                        Text("→ " + answer).font(.system(size: 12)).foregroundStyle(Color.accent.opacity(0.8))
                    }
                }
            }
        }
        .onAppear { showsDetail = item.kind == .decision && item.isOpen && item.detail != nil && item.detail!.count < 220 }
    }

    @ViewBuilder private var marker: some View {
        if item.kind == .todo {
            Button { items.toggleDone(item.id) } label: {
                Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(item.state == .done ? Color.accent : .white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help(item.state == .done ? "Wieder offen" : "Abhaken")
        } else {
            Image(systemName: item.isOpen ? "questionmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(item.isOpen ? Color.waiting : Color.accent)
        }
    }
}

// MARK: - Projects

/// Everything Yap knows about one project: its sessions, open items and what it has to say.
struct ProjectGroup: Identifiable {
    let root: String
    var sessions: [Session] = []
    var items: [OpenItem] = []
    var waiting: Reader.Waiting?
    /// Summaries not heard to the end yet.
    var unheard = 0
    var id: String { root }
    var bot: Bot? { sessions.first?.bot ?? Bot.at(root) }
    var name: String { bot?.name ?? Projects.shared.look(root).name }
    var isWaiting: Bool { sessions.contains { $0.state == .waiting } }
    var isWorking: Bool { sessions.contains { $0.state == .working } }
    var decisions: Int { items.filter { $0.kind == .decision }.count }

    /// Projects with something going on, the ones that want you first.
    @MainActor static var all: [ProjectGroup] {
        var byRoot: [String: ProjectGroup] = [:]
        for session in Agents.shared.sorted { byRoot[session.root, default: ProjectGroup(root: session.root)].sessions.append(session) }
        for group in Items.shared.byProject { byRoot[group.root, default: ProjectGroup(root: group.root)].items = group.items }
        for waiting in Reader.shared.waiting {
            let root = waiting.session?.root ?? waiting.id
            byRoot[root, default: ProjectGroup(root: root)].waiting = waiting
        }
        // A project that made a briefing lately stays in the list, so its briefings are a click away.
        let lately = Date().addingTimeInterval(-3 * 24 * 3600)
        for item in Briefing.shared.recent where item.date > lately {
            if let root = item.root, byRoot[root] == nil { byRoot[root] = ProjectGroup(root: root) }
        }
        for root in History.shared.unheardRoots {
            byRoot[root, default: ProjectGroup(root: root)].unheard = History.shared.unheard(root: root).count
        }
        func rank(_ g: ProjectGroup) -> Int {
            if g.waiting != nil || g.unheard > 0 { return 0 }
            if g.isWaiting { return 1 }
            if g.isWorking { return 2 }
            return g.items.isEmpty ? 4 : 3
        }
        return byRoot.values.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : ($0.items.last?.created ?? .distantPast) > ($1.items.last?.created ?? .distantPast)
        }
    }
}

/// A small pill with a count: ▶ 3 (new, click hears it) or ? 12 (decisions waiting).
struct CountPill: View {
    let symbol: String
    let count: Int
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 7, weight: .black))
            Text("\(count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.15), in: Capsule())
    }
}

// MARK: - Menu

/// The island when you point at it: only what matters. Hear what's new, see which
/// project wants you; everything else is one click away in the big island.
struct MenuView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var agents = Agents.shared
    @ObservedObject private var items = Items.shared
    @ObservedObject private var setup = Setup.shared
    @ObservedObject private var briefing = Briefing.shared
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var projects = Projects.shared
    @ObservedObject private var history = History.shared
    /// The project whose latest reports are folded out.
    @State private var unfolded: String?
    private let shown = 6

    init(unfolded: String? = nil) { _unfolded = State(initialValue: unfolded) }

    var body: some View {
        let groups = ProjectGroup.all
        VStack(alignment: .leading, spacing: 10) {
            if !setup.connected { connectBanner }
            if setup.yappyInstructions { yappyBanner }
            nowRow
            if groups.isEmpty && setup.connected {
                Text("Gerade ist nichts offen.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 8)
            } else {
                VStack(spacing: 1) {
                    ForEach(groups.prefix(shown)) { group in
                        row(group)
                        if unfolded == group.root {
                            // Fades in a little from above while the island grows; leaves quickly so it never overlaps.
                            latest(group).transition(.asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -8)).animation(.easeOut(duration: 0.22).delay(0.05)),
                                removal: .opacity.animation(.easeOut(duration: 0.1))))
                        }
                    }
                }
            }
            Hover { hovering in
                Button { Island.shared.open(.new) } label: {
                    HStack(spacing: 5) {
                        Text(groups.count > shown ? "Alles öffnen · \(groups.count - shown) weitere" : "Alles öffnen")
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(hovering ? 0.85 : 0.45))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Yap gross öffnen: Neues, Offenes, Briefings, Projekte")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(width: Island.menuWidth)
        .onAppear {
            items.reload()
            setup.refresh()
        }
    }

    /// Top: what is playing (folded away), else everything new in one click.
    @ViewBuilder private var nowRow: some View {
        let unheard = history.unheardCount
        if let current = reader.current, reader.isActive || reader.isPaused {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    PlayRow(symbol: reader.isPaused ? "play.fill" : "pause.fill",
                            title: current.projectName ?? "Yap", subtitle: reader.isPaused ? "pausiert" : "spricht") {
                        reader.togglePause()
                    }
                    FocusToggle()
                }
                if settings.focusMode && !reader.chunkText.isEmpty {
                    FocusReading(width: Island.menuWidth - 40, maxSize: 30)
                }
            }
        } else if unheard > 0 {
            PlayRow(symbol: "play.fill", title: unheard == 1 ? "1 neue Meldung" : "\(unheard) neue Meldungen",
                    subtitle: "alle anhören") { reader.hearAllUnheard() }
        }
    }

    private func row(_ group: ProjectGroup) -> some View {
        let open = unfolded == group.root
        return Hover { hovering in
            HStack(spacing: 10) {
                ProjectIcon(root: group.root, bot: group.bot, size: 20)
                Text(group.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if group.isWaiting {
                    Circle().fill(Color.waiting).frame(width: 6, height: 6).help("Wartet auf dich")
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(hovering || open ? 0.45 : 0))
                    .rotationEffect(.degrees(open ? 180 : 0))
                Spacer(minLength: 6)
                if group.unheard > 0 {
                    Button { reader.hearUnheard(root: group.root) } label: {
                        CountPill(symbol: "play.fill", count: group.unheard, color: .accent)
                    }
                    .buttonStyle(.plain)
                    .help(group.unheard == 1 ? "Die neue Meldung anhören" : "Die \(group.unheard) neuen Meldungen anhören")
                }
                if !group.items.isEmpty {
                    Button { Island.shared.openQuestions(group.root) } label: {
                        group.decisions > 0
                            ? CountPill(symbol: "questionmark", count: group.decisions, color: .waiting)
                            : CountPill(symbol: "checklist", count: group.items.count, color: .white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .help(group.decisions > 0 ? "Die offenen Fragen beantworten" : "Die offenen Todos")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(hovering || open ? Color.surface : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { unfolded = open ? nil : group.root }
            }
            .help(open ? "Zuklappen" : "Die letzten Meldungen")
        }
    }

    /// Under a project: its last few reports, each with a short name; a click hears it.
    private func latest(_ group: ProjectGroup) -> some View {
        let entries = history.latest(root: group.root)
        return VStack(alignment: .leading, spacing: 0) {
            if entries.isEmpty {
                Text("Noch keine Meldungen.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                    .padding(.horizontal, 8).padding(.vertical, 5)
            }
            ForEach(entries) { entry in LatestRow(entry: entry) }
            HStack(spacing: 14) {
                Button { Island.shared.open(.project(group.root)) } label: {
                    HStack(spacing: 3) { Text("Projekt öffnen"); Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 8, weight: .bold)) }
                }
                if !group.items.isEmpty {
                    Button { Island.shared.openQuestions(group.root) } label: {
                        Text(group.decisions > 0 ? (group.decisions == 1 ? "1 offene Frage" : "\(group.decisions) offene Fragen")
                             : group.items.count == 1 ? "1 Todo" : "\(group.items.count) Todos")
                    }
                }
                Spacer()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 8)
            .padding(.top, 5)
            .padding(.bottom, 6)
        }
        .padding(.leading, 22)
    }

    private var connectBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Yap ist noch nicht mit Claude Code verbunden.").font(.system(size: 13, weight: .medium))
            Text("Yap hängt sich als Hook ein: Es hört, wann eine Session fertig ist oder auf dich wartet, und gibt Claude die Anweisungen für die Zusammenfassung mit. Deine CLAUDE.md bleibt unberührt.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            Button("Verbinden") { setup.connect() }.buttonStyle(QuietButtonStyle(prominent: true))
            if let error = setup.error { Text(error).font(.system(size: 11)).foregroundStyle(Color.waiting) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var yappyBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Deine globale CLAUDE.md enthält noch die Anweisungen von Yappy.").font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("Yap gibt Claude seine eigenen mit. Beide zusammen verwirren Claude; Yap versteht die alten aber noch.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
            Button("Yappy-Anweisungen entfernen") { setup.removeYappyInstructions() }.buttonStyle(QuietButtonStyle())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// One report in the menu: heard or not, its short name, when. A click hears it.
private struct LatestRow: View {
    let entry: History.Entry
    @ObservedObject private var reader = Reader.shared

    private var playing: Bool { reader.current?.historyID == entry.id && (reader.isActive || reader.isPaused) }

    var body: some View {
        Hover { hovering in
            Button { reader.hear(entry: entry) } label: {
                HStack(spacing: 8) {
                    Image(systemName: playing ? "waveform" : hovering ? "play.fill" : "circle.fill")
                        .font(.system(size: playing || hovering ? 9 : 5))
                        .foregroundStyle(entry.heard && !playing && !hovering ? Color.white.opacity(0.22) : Color.accent)
                        .frame(width: 12)
                    Text(History.label(entry))
                        .font(.system(size: 12, weight: entry.heard ? .regular : .semibold))
                        .foregroundStyle(.white.opacity(entry.heard ? 0.6 : 0.95))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(entry.date.formatted(Calendar.current.isDateInToday(entry.date)
                                              ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated)))
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.35))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(playing ? Color.accent.opacity(0.1) : hovering ? Color.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Markup.plain(entry.text).prefix(300) + (entry.heard ? "\n\nNochmals anhören" : "\n\nAnhören"))
        }
    }
}

/// A wide play button with a line of what it plays.
struct PlayRow: View {
    let symbol: String
    let title: String
    var subtitle: String?
    let action: () -> Void

    var body: some View {
        Hover { hovering in
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 28, height: 28).background(Color.accent, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if let subtitle {
                            Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(hovering ? Color.surfaceHover : Color.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// An Orca bot's face: its avatar, or its initial when it has none.
struct BotAvatar: View {
    let bot: Bot
    var size: CGFloat

    var body: some View {
        Group {
            if let image = bot.image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                Text(bot.name.prefix(1).uppercased())
                    .font(.system(size: size * 0.5, weight: .bold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.surface)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// One summary in the history: click to hear it (again).
struct HistoryRow: View {
    let entry: History.Entry
    var showProject: Bool
    @ObservedObject private var reader = Reader.shared

    private var playing: Bool { reader.current?.historyID == entry.id && (reader.isActive || reader.isPaused) }

    var body: some View {
        Hover { hovering in
            Button { reader.hear(entry: entry) } label: {
                HStack(alignment: .top, spacing: 10) {
                    Group {
                        if showProject {
                            ProjectIcon(root: entry.root, bot: Bot.at(entry.cwd), size: 18)
                        } else {
                            Image(systemName: playing ? "waveform" : hovering ? "play.fill" : "circle.fill")
                                .font(.system(size: playing || hovering ? 10 : 6))
                                .foregroundStyle(entry.heard && !playing && !hovering ? Color.white.opacity(0.2) : Color.accent)
                                .frame(width: 18, height: 18)
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if showProject {
                                Text(History.shared.name(entry)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).fixedSize()
                            }
                            Text(History.label(entry)).foregroundStyle(.white.opacity(entry.heard ? 0.7 : 1)).lineLimit(1)
                            if showProject && !entry.heard { Circle().fill(Color.accent).frame(width: 5, height: 5) }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        Text(Markup.plain(entry.text)).font(.system(size: 12)).lineSpacing(2)
                            .foregroundStyle(.white.opacity(entry.heard ? 0.45 : 0.75)).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(entry.date.formatted(Calendar.current.isDateInToday(entry.date)
                                              ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated)))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.35))
                        .frame(minWidth: 44, alignment: .trailing)
                        .padding(.top, showProject ? 0 : 2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(playing ? Color.accent.opacity(0.1) : hovering ? Color.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help((entry.title.map { $0 + "\n" } ?? "") + (entry.heard ? "Nochmals anhören" : "Anhören"))
            .contextMenu {
                Button("Anhören") { reader.hear(entry: entry) }
                Button("Text kopieren") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.text, forType: .string)
                }
                if !entry.heard { Button("Als angehört markieren") { History.shared.markHeard(entry.id) } }
            }
        }
    }
}

/// A briefing in a list: click to open it, ready to play.
struct BriefingRow: View {
    let item: Briefing.Recent
    var showProject = true
    @ObservedObject private var briefing = Briefing.shared
    private var selected: Bool { briefing.url?.path == item.path && Island.shared.page == .briefings }

    var body: some View {
        Hover { hovering in
            Button { Briefing.shared.open(URL(fileURLWithPath: item.path)) } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "play.rectangle").font(.system(size: 12)).foregroundStyle(Color.accent)
                        .frame(height: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 13)).lineLimit(2)
                        if showProject, let project = item.project {
                            Text(project).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Text(item.date.formatted(Calendar.current.isDateInToday(item.date)
                                             ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated)))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(selected ? Color.surfaceHover : hovering ? Color.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Öffnen, um es abzuspielen · Rechtsklick für die Datei")
            .contextMenu {
                Button("Teilen (mit Ton) …") { Briefing.shared.share(item.path) }
                Button("Als Video fürs Handy …") { Briefing.shared.share(item.path, as: .video) }
                Button("Im Finder zeigen") { Briefing.shared.reveal(item.path) }
                Button("Im Browser öffnen") { Briefing.shared.openInBrowser(item.path) }
            }
        }
    }
}
