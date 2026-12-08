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
                .padding(1)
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
                    if let bot = group.session?.bot {
                        BotAvatar(bot: bot, size: 14)
                    } else {
                        Circle().fill(Color.project(group.id)).frame(width: 7, height: 7)
                    }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !reader.waiting.isEmpty { InboxStrip() }
            if let message = reader.message { Notice(text: message) }
            if reader.current != nil && !reader.chunkText.isEmpty && (reader.isActive || reader.isFinished) {
                Paragraph()
                Controls()
            }
            if let reading = reader.current {
                if reading.kind == .summary, !(reading.items.isEmpty && reading.closed.isEmpty) {
                    Divider().overlay(Color.white.opacity(0.08))
                    ItemsPanel(ids: reading.items, closed: reading.closed, session: reading.session,
                               root: reading.session?.root ?? "")
                } else if case .along = reading.kind, let session = reading.session, session.orca != nil {
                    InterveneField(session: session)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .frame(width: Island.readingWidth)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let bot = reader.current?.session?.bot {
                BotAvatar(bot: bot, size: 28)
            } else if let project = reader.current?.project {
                Circle().fill(Color.project(project)).frame(width: 8, height: 8)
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
        return session.title.map { "\(session.project) · \($0)" } ?? session.project
    }
}

/// The text as it is read: the spoken sentence bright, the word underlaid.
private struct Paragraph: View {
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        Text(highlighted)
            .font(.system(size: 15, weight: .regular))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isThinking ? 0.8 : 1)
            .italic(isThinking)
    }

    private var isThinking: Bool { reader.current?.kind == .along(thinking: true) }

    private var highlighted: AttributedString {
        var text = AttributedString(reader.chunkText)
        text.foregroundColor = .white.opacity(0.38)
        if let range = reader.sentenceRange, let r = Range(range, in: text) {
            text[r].foregroundColor = .white
        }
        if let range = reader.wordRange, let r = Range(range, in: text) {
            text[r].backgroundColor = Color.accent.opacity(0.28)
        }
        return text
    }
}

private struct Controls: View {
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(Color.accent).frame(width: max(geometry.size.width * reader.progress, 3))
                }
            }
            .frame(height: 3)
            HStack(spacing: 6) {
                icon("backward.fill", help: "Satz zurück (⌥⇧←)") { reader.previousSentence() }
                Button { reader.togglePause() } label: {
                    Image(systemName: reader.isFinished ? "arrow.counterclockwise"
                          : reader.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(Color.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .help(reader.isFinished ? "Nochmal hören" : reader.isPaused ? "Weiter (⌥⇧Leertaste)" : "Pause (⌥⇧Leertaste)")
                icon("forward.fill", help: "Nächster Satz (⌥⇧→)") { reader.nextSentence() }
                if !reader.queue.isEmpty && reader.isActive {
                    icon("forward.end.fill", help: "Überspringen, zur nächsten Ansage") { reader.skip() }
                }
                Spacer()
                HStack(spacing: 0) {
                    icon("minus", help: "Langsamer (⌥⇧↓)") { reader.changeSpeed(by: -0.1) }
                    Text(reader.speed.formatted(.number.precision(.fractionLength(1...2))) + "×")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .frame(minWidth: 40)
                    icon("plus", help: "Schneller (⌥⇧↑)") { reader.changeSpeed(by: 0.1) }
                }
                .background(Color.surface, in: Capsule())
            }
        }
    }

    private func icon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 28, height: 28)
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

// MARK: - Menu

/// The island when you point at it: running sessions, open items by project,
/// and the few switches that matter.
struct MenuView: View {
    @ObservedObject private var agents = Agents.shared
    @ObservedObject private var items = Items.shared
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var setup = Setup.shared
    @ObservedObject private var briefing = Briefing.shared
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !setup.connected { connectBanner }
            if setup.yappyInstructions { yappyBanner }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !reader.waiting.isEmpty { inbox }
                    if !agents.sessions.isEmpty { sessions }
                    if !items.byProject.isEmpty { openItems }
                    if !briefing.recent.isEmpty { briefings }
                    if agents.sessions.isEmpty && items.byProject.isEmpty && briefing.recent.isEmpty && reader.waiting.isEmpty && setup.connected {
                        Text("Gerade ist nichts offen.")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 520)
            .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(width: Island.menuWidth)
        .onAppear {
            items.reload()
            setup.refresh()
        }
    }

    private var sessions: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Sessions", trailing: agents.lastHeard.map {
                "zuletzt gehört " + RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date())
            })
            .padding(.bottom, 2)
            ForEach(agents.sorted.prefix(6)) { session in
                Hover { hovering in
                    Button { Orca.reveal(session) } label: {
                        HStack(spacing: 10) {
                            dot(session.state)
                            if let bot = session.bot { BotAvatar(bot: bot, size: 18) }
                            Text(session.bot?.name ?? session.project).font(.system(size: 13, weight: .medium))
                                .foregroundStyle(session.bot == nil ? Color.project(session.root) : .white)
                                .lineLimit(1).layoutPriority(1)
                            if let title = session.title {
                                Text(title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if session.state == .waiting {
                                Text("wartet").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.waiting)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(hovering ? Color.surface : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Zur Session")
                }
            }
        }
    }

    /// Projects with something to say, one row each with the start of what it says; a click hears it.
    private var inbox: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Wartet auf dich").padding(.bottom, 2)
            ForEach(reader.waiting) { group in
                Hover { hovering in
                    Button { reader.hear(group.id) } label: {
                        HStack(spacing: 10) {
                            if let bot = group.session?.bot {
                                BotAvatar(bot: bot, size: 18)
                            } else {
                                Circle().fill(Color.project(group.id)).frame(width: 8, height: 8)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(group.readings.last?.text ?? "").font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if group.readings.count > 1 {
                                Text("\(group.readings.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(Color.project(group.id))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(hovering ? Color.surface : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Jetzt vorlesen")
                }
            }
        }
    }

    /// The last briefings, to open and play again.
    private var briefings: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Briefings").padding(.bottom, 2)
            ForEach(briefing.recent.prefix(5)) { item in
                Hover { hovering in
                    Button { Briefing.shared.open(URL(fileURLWithPath: item.path)) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "play.rectangle").font(.system(size: 12)).foregroundStyle(Color.accent)
                            Text(item.title).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(RelativeDateTimeFormatter().localizedString(for: item.date, relativeTo: Date()))
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(hovering ? Color.surface : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Öffnen, um es abzuspielen · Rechtsklick für die Datei")
                    .contextMenu {
                        Button("Teilen (mit Ton) …") { Briefing.shared.share(item.path) }
                        Button("Im Finder zeigen") { Briefing.shared.reveal(item.path) }
                        Button("Im Browser öffnen") { Briefing.shared.openInBrowser(item.path) }
                    }
                }
            }
        }
    }

    private func dot(_ state: Session.State) -> some View {
        Circle()
            .fill(state == .waiting ? Color.waiting : state == .working ? Color.accent : Color.white.opacity(0.25))
            .frame(width: 7, height: 7)
    }

    private var openItems: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(items.byProject, id: \.root) { group in
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: (group.root as NSString).lastPathComponent,
                                 trailing: group.items.count == 1 ? "1 offen" : "\(group.items.count) offen")
                    // One panel per session that raised them, so answers go to the right one.
                    ForEach(Self.bySession(group.items), id: \.key) { part in
                        ItemsPanel(ids: part.items.map(\.id), session: part.session, root: group.root)
                    }
                }
            }
        }
    }

    private static func bySession(_ items: [OpenItem]) -> [(key: String, session: Session?, items: [OpenItem])] {
        var order: [String] = []
        var groups: [String: [OpenItem]] = [:]
        for item in items {
            let key = item.sessionID ?? item.root
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.map { key in (key, Agents.shared.sessions[key], groups[key]!) }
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 6) {
                Text("Mitlesen").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).padding(.trailing, 2)
                ForEach(LiveMode.allCases) { mode in
                    Button { settings.live = mode } label: {
                        Text(mode.title)
                            .font(.system(size: 11, weight: settings.live == mode ? .semibold : .regular))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .foregroundStyle(settings.live == mode ? Color.black : .white.opacity(0.7))
                            .background(settings.live == mode ? Color.accent : Color.surface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(mode.detail)
                }
                Spacer()
            }
            HStack(spacing: 12) {
                Button { Island.shared.menuOpen = false; AppDelegate.readSelection() } label: {
                    HStack(spacing: 6) { Text("Markierung vorlesen"); KeyCaps("⌥", "⇧", "R") }
                }
                .buttonStyle(.plain)
                Spacer()
                Button { settings.announce.toggle() } label: {
                    Image(systemName: settings.announce ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(.plain)
                .help(settings.announce ? "Ansagen stummschalten" : "Ansagen wieder einschalten")
                Button { SettingsWindow.shared.show() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).help("Einstellungen")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.plain).help("Yap beenden")
            }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.6))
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
