import AppKit
import SwiftUI
import WebKit

/// The island opened all the way: the same places on the left every time
/// (new, open, briefings, history, then the projects), the page on the right,
/// and the player along the bottom for whatever is being read.
struct BigView: View {
    @ObservedObject private var island = Island.shared
    @ObservedObject private var items = Items.shared
    @ObservedObject private var history = History.shared
    @ObservedObject private var briefing = Briefing.shared
    @ObservedObject private var agents = Agents.shared
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var projects = Projects.shared

    var body: some View {
        let groups = ProjectGroup.all
        VStack(spacing: 0) {
            BigHeader()
            line
            HStack(spacing: 0) {
                sidebar(groups)
                Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
                VStack(spacing: 0) {
                    NowAsking()
                    page(groups)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxHeight: .infinity)
            .clipped()
            SendAllBar()
            line
            PlayerBar().layoutPriority(1)
        }
        .frame(width: island.bigSize.width, height: island.bigSize.height)
        .onAppear { items.reload() }
    }

    private var line: some View { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }

    // MARK: Sidebar

    private func sidebar(_ groups: [ProjectGroup]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                let unheard = history.unheardCount
                NavRow(page: .new, symbol: "headphones", title: "Neu", count: unheard, color: .accent)
                NavRow(page: .open, symbol: "questionmark.circle", title: "Offen", count: items.open.count, color: .waiting)
                NavRow(page: .briefings, symbol: "play.rectangle", title: "Briefings", count: briefing.recent.count, color: nil)
                NavRow(page: .history, symbol: "clock", title: "Verlauf", count: 0, color: nil)
                if !groups.isEmpty {
                    SectionLabel(text: "Projekte").padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                    ForEach(groups) { group in
                        NavRow(page: .project(group.root), root: group.root, bot: group.bot, title: group.name,
                               count: group.unheard, color: .accent, decisions: group.decisions,
                               waiting: group.isWaiting, working: group.isWorking)
                    }
                }
            }
            .padding(10)
        }
        .scrollIndicators(.never)
        .frame(width: 230)
    }

    // MARK: Pages

    @ViewBuilder private func page(_ groups: [ProjectGroup]) -> some View {
        switch island.page ?? .new {
        case .new: NewPage()
        case .open: OpenPage(groups: groups)
        case .briefings: BriefingsPage()
        case .history: HistoryPage(root: nil)
        case .project(let root):
            if let group = groups.first(where: { $0.root == root }) {
                ProjectPage(group: group)
            } else {
                ProjectPage(group: ProjectGroup(root: root))
            }
        }
    }
}

/// One place in the sidebar.
private struct NavRow: View {
    let page: Island.Page
    var symbol: String?
    var root: String?
    var bot: Bot?
    let title: String
    let count: Int
    let color: Color?
    var decisions = 0
    var waiting = false
    var working = false
    @ObservedObject private var island = Island.shared

    var body: some View {
        let selected = island.page == page
        Hover { hovering in
            Button { island.open(page) } label: {
                HStack(spacing: 9) {
                    if let root {
                        ProjectIcon(root: root, bot: bot, size: 18)
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7)).frame(width: 18)
                    }
                    Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                    if waiting {
                        Circle().fill(Color.waiting).frame(width: 6, height: 6).help("Wartet auf dich")
                    }
                    Spacer(minLength: 4)
                    if root != nil {
                        if count > 0 { Circle().fill(Color.accent).frame(width: 6, height: 6).help("Neues") }
                        if decisions > 0 {
                            Text("\(decisions)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.waiting)
                        }
                    } else if count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(color ?? .white.opacity(0.4))
                    }
                }
                .foregroundStyle(selected ? .white : .white.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(selected ? Color.surfaceHover : hovering ? Color.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Send all

/// When you answered things in several places: one button sends them all, each to its session.
private struct SendAllBar: View {
    @ObservedObject private var items = Items.shared

    var body: some View {
        let pending = items.pending
        let answers = pending.reduce(0) { $0 + $1.answers }
        if !pending.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.up.fill").font(.system(size: 12)).foregroundStyle(Color.accent)
                Text(summary(answers: answers, comments: pending.filter(\.comment).count, sessions: pending.count))
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                if pending.contains(where: { items.sending.contains($0.key) }) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { items.sendAll() } label: {
                        Label(pending.count == 1 ? "Senden" : "Alle senden", systemImage: "arrow.up")
                    }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .help("Jede Antwort geht an die Session, die gefragt hat. Orca-Chats bekommen sie sofort, andere mit deinem nächsten Prompt dort.")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Color.accent.opacity(0.07))
            .overlay(alignment: .top) { Rectangle().fill(Color.accent.opacity(0.2)).frame(height: 1) }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func summary(answers: Int, comments: Int, sessions: Int) -> String {
        var parts: [String] = []
        if answers > 0 { parts.append(answers == 1 ? "1 Antwort" : "\(answers) Antworten") }
        if comments > 0 { parts.append(comments == 1 ? "1 Notiz" : "\(comments) Notizen") }
        return parts.joined(separator: " und ") + (sessions == 1 ? " für eine Session" : " für \(sessions) Sessions") + " bereit"
    }
}

// MARK: - Now asking

/// Above every page: what the summary being read asks of you, to answer while you listen.
private struct NowAsking: View {
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var items = Items.shared

    /// The items the card shows; the pages below leave them out, so nothing shows twice.
    @MainActor static var shownIDs: Set<UUID> {
        let reader = Reader.shared
        guard let reading = reader.current, reading.kind == .summary,
              reader.isActive || reader.isPaused || reader.isFinished else { return [] }
        return Set(reading.items)
    }

    var body: some View {
        if let reading = reader.current, !Self.shownIDs.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accent)
                    Text("Zu dem, was gerade läuft").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                .padding(.bottom, 8)
                ScrollView {
                    ReadingItemsCard(reading: reading)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

// MARK: - Header

private struct BigHeader: View {
    @ObservedObject private var island = Island.shared
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        HStack(spacing: 14) {
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Spacer()
            Menu {
                Picker("Mitlesen", selection: $settings.live) {
                    ForEach(LiveMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.inline)
            } label: {
                Text("Mitlesen: \(settings.live.title)")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(settings.live.detail)
            Button { island.closeBig(); AppDelegate.readSelection() } label: {
                HStack(spacing: 6) { Text("Markierung vorlesen"); KeyCaps("⌥", "⇧", "R") }
            }
            .buttonStyle(.plain)
            Button { settings.announce.toggle() } label: {
                Image(systemName: settings.announce ? "speaker.wave.2.fill" : "speaker.slash.fill")
            }
            .buttonStyle(.plain)
            .help(settings.announce ? "Ansagen stummschalten" : "Ansagen wieder einschalten")
            Button { island.closeBig(); SettingsWindow.shared.show() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.plain).help("Einstellungen")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(.plain).help("Yap beenden")
            Button { island.closeBig() } label: { Image(systemName: "xmark") }
                .buttonStyle(QuietButtonStyle())
                .help("Schliessen (esc) · was läuft, läuft weiter")
        }
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.65))
        .padding(.horizontal, 18)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private var title: String {
        switch island.page ?? .new {
        case .new: "Neu"
        case .open: "Offen"
        case .briefings: "Briefings"
        case .history: "Verlauf"
        case .project(let root): Bot.at(root)?.name ?? Projects.shared.look(root).name
        }
    }
}

// MARK: - New

/// Everything not heard yet, by project, to hear in one go.
private struct NewPage: View {
    @ObservedObject private var history = History.shared
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        let unheard = history.entries.filter { !$0.heard }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if unheard.isEmpty {
                    Empty(text: "Alles gehört.")
                } else {
                    let roots = roots(unheard)
                    HStack(spacing: 12) {
                        Text(roots.count == 1 ? "\(unheard.count) aus einem Projekt" : "\(unheard.count) aus \(roots.count) Projekten")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                        Spacer()
                        PillButton(title: "Alle anhören") { reader.hearAllUnheard() }
                    }
                    .padding(.horizontal, 8)
                    ForEach(roots, id: \.self) { root in
                        VStack(alignment: .leading, spacing: 2) {
                            ProjectHeading(root: root) {
                                MarkHeardButton(root: root)
                                PillButton(title: "Anhören", quiet: true) { reader.hearUnheard(root: root) }
                            }
                            .padding(.bottom, 4)
                            ForEach(history.unheard(root: root)) { entry in HistoryRow(entry: entry, showProject: false) }
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
        .scrollIndicators(.never)
    }

    private func roots(_ entries: [History.Entry]) -> [String] {
        var seen = Set<String>()
        return entries.map(\.root).filter { seen.insert($0).inserted }
    }
}

// MARK: - Open

/// The open items, project by project, session by session, the questions first.
/// Above them a filter: questions or todos, and one project or all.
private struct OpenPage: View {
    let groups: [ProjectGroup]
    @ObservedObject private var island = Island.shared
    @State private var kind = Kind.all

    enum Kind { case all, decisions, todos }

    var body: some View {
        let hidden = NowAsking.shownIDs
        let withItems = groups.filter { $0.items.contains { !hidden.contains($0.id) } }
        let scoped = withItems.filter { island.openFilter == nil || $0.root == island.openFilter }
        let items = scoped.flatMap(\.items).filter { !hidden.contains($0.id) }
        let shown: [(group: ProjectGroup, items: [OpenItem])] = scoped.compactMap { group in
            let mine = group.items.filter { !hidden.contains($0.id) && matches($0) }
            return mine.isEmpty ? nil : (group, mine)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                filters(items: items, projects: withItems)
                if shown.isEmpty {
                    Empty(text: items.isEmpty ? "Nichts offen." : kind == .decisions ? "Keine offenen Fragen." : "Keine Todos.")
                }
                ForEach(shown, id: \.group.id) { part in
                    VStack(alignment: .leading, spacing: 14) {
                        ProjectHeading(root: part.group.root) {
                            Text(counts(part.items)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                            if island.openFilter == nil {
                                Button("Nur dieses") { island.openFilter = part.group.root }
                                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                            }
                            Button("Projekt") { island.open(.project(part.group.root)) }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        }
                        ItemsBySession(items: part.items, root: part.group.root)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 8)
                    .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.05)))
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
        .scrollIndicators(.never)
    }

    private func matches(_ item: OpenItem) -> Bool {
        switch kind {
        case .all: true
        case .decisions: item.kind == .decision
        case .todos: item.kind == .todo
        }
    }

    private func filters(items: [OpenItem], projects: [ProjectGroup]) -> some View {
        let decisions = items.filter { $0.kind == .decision }.count
        return HStack(spacing: 6) {
            chip("Alle", count: items.count, on: kind == .all) { kind = .all }
            chip("Fragen", count: decisions, on: kind == .decisions, color: .waiting) { kind = .decisions }
            chip("Todos", count: items.count - decisions, on: kind == .todos) { kind = .todos }
            Spacer()
            if let root = island.openFilter {
                HStack(spacing: 6) {
                    ProjectIcon(root: root, bot: Bot.at(root), size: 14)
                    Text(Bot.at(root)?.name ?? Projects.shared.look(root).name).lineLimit(1)
                    Button { island.openFilter = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .help("Alle Projekte zeigen")
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.leading, 9).padding(.trailing, 5).padding(.vertical, 4)
                .background(Color.surfaceHover, in: Capsule())
            } else if projects.count > 1 {
                Menu {
                    ForEach(projects) { group in
                        Button(group.name + " · \(group.items.count)") { island.openFilter = group.root }
                    }
                } label: {
                    Text("Alle Projekte")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: 12))
            }
        }
    }

    private func chip(_ title: String, count: Int, on: Bool, color: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)").monospacedDigit().foregroundStyle(on ? (color ?? .white) : (color ?? .white).opacity(0.5))
            }
            .font(.system(size: 12, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? .white : .white.opacity(0.6))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(on ? Color.surfaceHover : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func counts(_ items: [OpenItem]) -> String {
        let decisions = items.filter { $0.kind == .decision }.count
        let todos = items.count - decisions
        var parts: [String] = []
        if decisions > 0 { parts.append(decisions == 1 ? "1 Frage" : "\(decisions) Fragen") }
        if todos > 0 { parts.append(todos == 1 ? "1 Todo" : "\(todos) Todos") }
        return parts.joined(separator: " · ")
    }
}

/// Open items split by the session they came from, newest session first, each with
/// its name, how old it is and its own send line; the questions before the todos.
/// Sessions quiet for over a week fold away below.
struct ItemsBySession: View {
    let items: [OpenItem]
    let root: String
    @State private var showsOlder = false

    private static let stale: TimeInterval = 7 * 24 * 3600

    var body: some View {
        let parts = self.parts
        let fresh = parts.filter { !$0.stale }
        let older = parts.filter(\.stale)
        VStack(alignment: .leading, spacing: 18) {
            ForEach(fresh, id: \.key) { part in section(part) }
            if !older.isEmpty {
                Button { withAnimation(.easeOut(duration: 0.2)) { showsOlder.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showsOlder ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                        Text("Älter als eine Woche · \(older.reduce(0) { $0 + $1.items.count }) "
                             + (older.count == 1 ? "aus einer Session" : "aus \(older.count) Sessions"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                if showsOlder || fresh.isEmpty {
                    ForEach(older, id: \.key) { part in section(part).opacity(0.85) }
                }
            }
        }
        .onChange(of: root) { _, _ in showsOlder = false }
    }

    private func section(_ part: Part) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SessionLine(part: part)
            ItemsPanel(ids: part.items.map(\.id), session: part.session, root: root)
                .padding(.leading, 8)
        }
        .padding(.horizontal, 8)
    }

    struct Part {
        let key: String
        let session: Session?
        let items: [OpenItem]
        var newest: Date { items.map(\.created).max() ?? .distantPast }
        var stale: Bool { Date().timeIntervalSince(newest) > ItemsBySession.stale }
        var title: String { session?.title ?? items.compactMap(\.sessionTitle).last ?? "Ohne Session" }
    }

    private var parts: [Part] {
        var groups: [String: [OpenItem]] = [:]
        for item in items { groups[item.sessionID ?? item.root, default: []].append(item) }
        return groups.map { key, items in
            // The questions first, each kind in the order it came.
            let sorted = items.sorted { a, b in
                a.kind != b.kind ? a.kind == .decision : a.created < b.created
            }
            return Part(key: key, session: Agents.shared.sessions[key], items: sorted)
        }
        .sorted { $0.newest > $1.newest }
    }
}

/// Above a session's items: whether it still runs, its name, how old its newest item is.
private struct SessionLine: View {
    let part: ItemsBySession.Part

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(part.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            if part.session?.state == .waiting {
                Text("wartet").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.waiting)
            }
            Text(part.newest.formatted(.relative(presentation: .named)))
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35)).lineLimit(1)
            Spacer(minLength: 4)
            if let session = part.session, session.app != nil {
                Button { Island.shared.closeBig(); Orca.reveal(session) } label: {
                    Image(systemName: "arrow.up.forward").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.35))
                .help("Zur Session")
            }
        }
    }

    private var color: Color {
        switch part.session?.state {
        case .waiting: .waiting
        case .working: .accent
        case nil: .white.opacity(0.15)
        default: .white.opacity(0.35)
        }
    }
}

// MARK: - Briefings

/// The briefings on the left, the open one on the right, playing with the voice.
private struct BriefingsPage: View {
    @ObservedObject private var briefing = Briefing.shared

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(byDay(briefing.recent), id: \.day) { part in
                        VStack(alignment: .leading, spacing: 2) {
                            SectionLabel(text: part.day).padding(.horizontal, 8).padding(.bottom, 2)
                            ForEach(part.items) { item in BriefingRow(item: item) }
                        }
                    }
                    Button { NSWorkspace.shared.open(BriefingExport.folder) } label: {
                        HStack(spacing: 4) { Image(systemName: "folder"); Text("Ordner") }
                    }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 8)
                    .help("~/Dokumente/Yap Briefings im Finder öffnen")
                }
                .padding(12)
            }
            .scrollIndicators(.never)
            .frame(width: 270)
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
            VStack(spacing: 0) {
                if briefing.url != nil {
                    pageHeader
                    BriefingPageView(url: briefing.url)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding([.horizontal, .bottom], 14)
                } else {
                    Empty(text: briefing.recent.isEmpty ? "Noch keine Briefings. Sag „Yap, zeig mir …“ in einer Session." : "")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            if briefing.url == nil, let newest = briefing.recent.first { briefing.load(URL(fileURLWithPath: newest.path)) }
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 12) {
            Text(briefing.title ?? "Briefing").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let status = briefing.shareStatus {
                Text(status).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            Spacer()
            if let path = briefing.url?.path {
                Button("Teilen …") { briefing.shareCurrent() }
                    .buttonStyle(QuietButtonStyle())
                    .help("Eine Kopie mit Yaps Stimme darin, die in jedem Browser abspielt")
                Button { briefing.shareCurrent(as: .video) } label: { Label("Video", systemImage: "iphone") }
                    .buttonStyle(QuietButtonStyle())
                    .help("Ein Video im Hochformat mit Yaps Stimme, fürs Handy (per AirDrop in die Fotos)")
                Button { briefing.reveal(path) } label: { Image(systemName: "folder") }
                    .buttonStyle(QuietButtonStyle()).help("Im Finder zeigen")
                Button { briefing.openInBrowser(path) } label: { Image(systemName: "safari") }
                    .buttonStyle(QuietButtonStyle()).help("Im Browser öffnen (ohne Stimme)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func byDay(_ items: [Briefing.Recent]) -> [(day: String, items: [Briefing.Recent])] {
        var order: [String] = []
        var groups: [String: [Briefing.Recent]] = [:]
        for item in items {
            let day = dayName(item.date)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(item)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

/// Hosts the briefing's web view, which outlives the island (the voice goes on when it closes).
private struct BriefingPageView: NSViewRepresentable {
    /// Changes when another page loads, so the view is put in again.
    let url: URL?

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.wantsLayer = true
        holder.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        guard let web = Briefing.shared.web, web.superview !== holder else { return }
        web.removeFromSuperview()
        web.frame = holder.bounds
        web.autoresizingMask = [.width, .height]
        holder.addSubview(web)
    }
}

// MARK: - History

/// Everything Yap was told, newest first, by day; of one project, or of all.
private struct HistoryPage: View {
    let root: String?
    @ObservedObject private var history = History.shared

    var body: some View {
        let entries = Array((root.map { r in history.recent.filter { $0.root == r } } ?? history.recent).prefix(200))
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if entries.isEmpty { Empty(text: "Noch nichts gesagt.") }
                ForEach(byDay(entries), id: \.day) { part in
                    VStack(alignment: .leading, spacing: 2) {
                        SectionLabel(text: part.day).padding(.horizontal, 8).padding(.bottom, 2)
                        ForEach(part.entries) { entry in HistoryRow(entry: entry, showProject: root == nil) }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
        .scrollIndicators(.never)
    }

    private func byDay(_ entries: [History.Entry]) -> [(day: String, entries: [History.Entry])] {
        var order: [String] = []
        var groups: [String: [History.Entry]] = [:]
        for entry in entries {
            let day = dayName(entry.date)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(entry)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

// MARK: - Project

/// One project: what's new and what's open on the left; its sessions, briefings and history on the right.
private struct ProjectPage: View {
    let group: ProjectGroup
    @ObservedObject private var history = History.shared
    @ObservedObject private var briefing = Briefing.shared
    @ObservedObject private var reader = Reader.shared
    @State private var allHistory = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    let unheard = history.unheard(root: group.root)
                    if !unheard.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 10) {
                                SectionLabel(text: "Neu · \(unheard.count)")
                                MarkHeardButton(root: group.root)
                                PillButton(title: "Anhören") { reader.hearUnheard(root: group.root) }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                            ForEach(unheard) { entry in HistoryRow(entry: entry, showProject: false) }
                        }
                    }
                    let open = group.items.filter { !NowAsking.shownIDs.contains($0.id) }
                    if !open.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionLabel(text: "Offen", trailing: "\(open.count)").padding(.horizontal, 8)
                            ItemsBySession(items: open, root: group.root).padding(.horizontal, 8)
                        }
                    }
                    if unheard.isEmpty && group.items.isEmpty {
                        Empty(text: "Nichts Neues und nichts offen.")
                    }
                    let heard = history.heard(root: group.root)
                    if !heard.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Button { withAnimation(.easeOut(duration: 0.2)) { allHistory.toggle() } } label: {
                                HStack(spacing: 6) {
                                    SectionLabel(text: "Früher gehört · \(heard.count)").fixedSize()
                                    Image(systemName: allHistory ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.4))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                            if allHistory {
                                ForEach(heard.prefix(100)) { entry in HistoryRow(entry: entry, showProject: false) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(24)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !group.sessions.isEmpty { sessions }
                    let pages = briefing.recent.filter { $0.root == group.root }
                    if !pages.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            SectionLabel(text: "Briefings", trailing: "\(pages.count)").padding(.horizontal, 8).padding(.bottom, 2)
                            ForEach(pages.prefix(5)) { item in BriefingRow(item: item, showProject: false) }
                            if pages.count > 5 {
                                Button("Alle Briefings") { Island.shared.open(.briefings) }
                                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                                    .padding(.leading, 8).padding(.top, 2)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .scrollIndicators(.never)
            .frame(width: 300)
        }
        .onChange(of: group.root) { _, _ in allHistory = false }
    }

    private var sessions: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(text: "Sessions").padding(.horizontal, 8).padding(.bottom, 2)
            ForEach(group.sessions) { session in
                Hover { hovering in
                    Button { Island.shared.closeBig(); Orca.reveal(session) } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(session.state == .waiting ? Color.waiting : session.state == .working ? Color.accent : Color.white.opacity(0.25))
                                .frame(width: 7, height: 7)
                            Text(session.title ?? session.project).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 4)
                            if session.state == .waiting {
                                Text("wartet").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.waiting)
                            }
                            Image(systemName: "arrow.up.forward").font(.system(size: 10)).foregroundStyle(.white.opacity(0.3))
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
}

// MARK: - Player

/// Along the bottom: what is being read, with its controls; a briefing shows its steps.
/// With nothing playing, everything new in one click.
private struct PlayerBar: View {
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var briefing = Briefing.shared
    @ObservedObject private var history = History.shared

    var body: some View {
        HStack(spacing: 14) {
            if let current = reader.current, reader.isActive || reader.isPaused || reader.isFinished {
                controls
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(title(current)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        if let detail = detail(current) {
                            Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        }
                    }
                    Text(sentence).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    progress(current)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                speed
                Button { reader.stop() } label: { Image(systemName: "xmark") }
                    .buttonStyle(QuietButtonStyle()).help("Aufhören")
            } else if briefing.url != nil && Island.shared.page == .briefings && !briefing.steps.isEmpty {
                IdlePlay(text: "„\(briefing.title ?? "Briefing")“ abspielen · \(briefing.steps.count) Schritte") { briefing.play() }
                Spacer()
            } else {
                let unheard = history.unheardCount
                if unheard > 0 {
                    IdlePlay(text: unheard == 1 ? "1 neue Meldung anhören" : "\(unheard) neue Meldungen anhören") { reader.hearAllUnheard() }
                } else {
                    Text("Gerade läuft nichts.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                }
                Spacer()
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(height: 64)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            icon("backward.fill", help: reader.isBriefing ? "Schritt zurück" : "Satz zurück (⌥⇧←)") {
                if reader.isBriefing { briefing.play(from: max(briefing.step - 1, 0)) } else { reader.previousSentence() }
            }
            Button { reader.isFinished ? reader.replay() : reader.togglePause() } label: {
                Image(systemName: reader.isFinished ? "arrow.counterclockwise" : reader.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 34)
                    .background(Color.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .help(reader.isPaused ? "Weiter (⌥⇧Leertaste)" : "Pause (⌥⇧Leertaste)")
            icon("forward.fill", help: reader.isBriefing ? "Nächster Schritt" : "Nächster Satz (⌥⇧→)") {
                if reader.isBriefing, briefing.step + 1 < briefing.steps.count { briefing.play(from: briefing.step + 1) } else { reader.nextSentence() }
            }
            if !reader.queue.isEmpty && reader.isActive {
                icon("forward.end.fill", help: "Überspringen, zur nächsten Ansage") { reader.skip() }
            }
        }
    }

    private var speed: some View {
        HStack(spacing: 0) {
            icon("minus", help: "Langsamer (⌥⇧↓)") { reader.changeSpeed(by: -0.1) }
            Text(reader.speed.formatted(.number.precision(.fractionLength(1...2))) + "×")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(minWidth: 40)
            icon("plus", help: "Schneller (⌥⇧↑)") { reader.changeSpeed(by: 0.1) }
        }
        .background(Color.surface, in: Capsule())
    }

    @ViewBuilder private func progress(_ current: Reader.Reading) -> some View {
        if current.kind == .briefing, briefing.steps.count > 1 {
            HStack(spacing: 3) {
                ForEach(0..<briefing.steps.count, id: \.self) { i in
                    Capsule().fill(i <= briefing.step ? Color.accent : Color.white.opacity(0.12))
                        .frame(height: 3)
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture { briefing.play(from: i) }
                        .help("Schritt \(i + 1)")
                }
            }
        } else {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(Color.accent).frame(width: max(geometry.size.width * reader.progress, 3))
                }
            }
            .frame(height: 3)
        }
    }

    private var sentence: String {
        let text = reader.chunkText as NSString
        guard let range = reader.sentenceRange, range.location != NSNotFound, NSMaxRange(range) <= text.length else {
            return reader.chunkText.replacingOccurrences(of: "\n", with: " ")
        }
        return text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func title(_ reading: Reader.Reading) -> String {
        switch reading.kind {
        case .briefing: return briefing.title ?? "Briefing"
        case .selection: return "Markierter Text"
        default: return reading.projectName ?? "Yap"
        }
    }

    private func detail(_ reading: Reader.Reading) -> String? {
        if reading.kind == .briefing, !briefing.steps.isEmpty {
            return "Schritt \(max(briefing.step, 0) + 1) von \(briefing.steps.count)"
        }
        if case .along(let thinking) = reading.kind { return thinking ? "denkt nach" : "liest mit" }
        if reading.kind == .summary { return reading.session?.title }
        return nil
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

// MARK: - Bits

/// A small play button with a word: ▶ Anhören.
private struct PillButton: View {
    let title: String
    var quiet = false
    let action: () -> Void

    var body: some View {
        Hover { hovering in
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                    Text(title).font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(quiet && !hovering ? Color.accent : .black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(quiet && !hovering ? Color.accent.opacity(0.14) : Color.accent, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// ✓: everything of a project counts as heard.
private struct MarkHeardButton: View {
    let root: String

    var body: some View {
        Button { History.shared.markAllHeard(root: root) } label: {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Alle als angehört markieren")
    }
}

/// With nothing playing: one quiet line that plays what's waiting.
private struct IdlePlay: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Hover { hovering in
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: "play.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 30, height: 30).background(Color.accent.opacity(hovering ? 1 : 0.85), in: Circle())
                    Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// A project's name with its icon, and actions on the right.
private struct ProjectHeading<Actions: View>: View {
    let root: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            ProjectIcon(root: root, bot: Bot.at(root), size: 18)
            Text(Bot.at(root)?.name ?? Projects.shared.look(root).name).font(.system(size: 13, weight: .semibold))
            Spacer()
            actions()
        }
        .padding(.horizontal, 8)
    }
}

private struct Empty: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.4)).padding(8)
    }
}

/// "Heute", "Gestern", else the weekday and date.
private func dayName(_ date: Date) -> String {
    let calendar = Calendar.current
    return calendar.isDateInToday(date) ? "Heute"
        : calendar.isDateInYesterday(date) ? "Gestern"
        : date.formatted(.dateTime.weekday(.wide).day().month(.wide))
}
