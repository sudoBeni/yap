import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Yap's only window: a black shape that grows out of the notch.
///
/// - At rest a small pill around the notch: the mark on the left, sessions
///   waiting for you and open items on the right. Pointing at it opens the menu.
/// - While reading it opens under the notch with the text, the open items
///   and a line for your answers; a click on the strip beside the notch folds it.
/// - Opened all the way ("gross") it grows over most of the screen: everything
///   new, the open items, the briefings and the projects, with the player below.
///   It stays until esc, ✕ or a click on the strip.
///
/// Without a notch (an external display) it hangs from the menu bar the same way.
@MainActor
final class Island: ObservableObject {
    static let shared = Island()
    static let readingWidth: CGFloat = 520
    static let menuWidth: CGFloat = 340

    /// What the big island shows.
    enum Page: Hashable {
        case new, open, briefings, history
        case project(String)
    }

    @Published private(set) var shown = false { didSet { FloatCard.shared.sync() } }
    @Published private(set) var reading = false { didSet { FloatCard.shared.sync() } }
    /// While reading: the text is showing, not just the pill. Kept from one
    /// reading to the next: folded, Yap only reads aloud.
    @Published var expanded = true { didSet { FloatCard.shared.sync() } }
    /// Folded, the pointer rests on the notch: the reading shows until it leaves.
    @Published private(set) var peeking = false { didSet { FloatCard.shared.sync() } }
    /// The reading shows, opened or peeked at.
    var showsText: Bool { expanded || peeking }
    /// Just folded with the pointer still on it: no peek until it leaves.
    private var peekBlocked = false
    private var outsideClicks: Any?
    /// The reading was dragged away from the notch: its card's top-left corner
    /// on the screen. Nil: it folds out under the notch.
    @Published var floatOrigin: CGPoint? = Island.savedFloatOrigin {
        didSet {
            if let floatOrigin {
                UserDefaults.standard.set([floatOrigin.x, floatOrigin.y], forKey: "floatOrigin")
            } else {
                UserDefaults.standard.removeObject(forKey: "floatOrigin")
            }
            FloatCard.shared.sync()
        }
    }
    var detached: Bool { floatOrigin != nil }
    @Published var menuOpen = false { didSet { if !menuOpen { endKeyboardOpen() } } }
    /// Size of the notch (or the stand-in for one).
    @Published private(set) var notch = CGSize(width: 190, height: 32)
    /// The big island is open, on this page.
    @Published private(set) var page: Page? { didSet { FloatCard.shared.sync() } }
    /// Size of the big island on this screen.
    @Published private(set) var bigSize = CGSize(width: 1200, height: 760)
    var isBig: Bool { page != nil }
    /// On the open page: only this project's items.
    @Published var openFilter: String?

    private var panel: NSPanel?
    private var islandSize: CGSize = .zero
    private var monitors: [Any] = []
    private var hoverTimer: Timer?
    private var openedByKey = false
    private var escapeKey: UInt32?
    private var clickMonitor: Any?
    private var subscriptions: Set<AnyCancellable> = []
    private var bigKeys: Any?

    /// The built-in display with its notch, else the main screen.
    static var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    func start() {
        // A click outside folds the open reading (clicks on Yap's own windows don't come here).
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.reading, self.showsText, !self.isBig,
                      !self.containsPointer, !FloatCard.shared.containsPointer else { return }
                self.fold()
            }
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.present() }
            .store(in: &subscriptions)
        present()
    }

    // MARK: Reading

    func showReading() {
        reading = true
        menuOpen = false
    }

    func hideReading() {
        reading = false
        peeking = false
    }

    /// A click on the notch or the handle: a peek stays open, an open reading folds.
    func toggleExpanded() {
        if peeking && !expanded {
            peeking = false
            expanded = true
        } else if expanded {
            fold()
        } else {
            expanded = true
        }
        if expanded { menuOpen = false }
    }

    /// Folds the reading; it opens again only once the pointer has left and come back.
    func fold() {
        expanded = false
        peeking = false
        peekBlocked = containsPointer
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    /// The pointer is on the island, or you are typing in it: don't fold it away.
    var isBusy: Bool {
        if containsPointer || FloatCard.shared.containsPointer || FloatCard.shared.dragging { return true }
        guard let panel, panel.isKeyWindow else { return false }
        return panel.firstResponder is NSTextView
    }

    /// The menu can open: nothing is being read, or the reading is folded away.
    /// The notch stays home: with the reading moved away, its menu still opens there.
    var menuAvailable: Bool { page == nil && (!reading || !expanded || detached) }

    /// Pointing at the notch while a folded reading plays shows it, not the menu.
    private var peekAvailable: Bool { page == nil && reading && !expanded && !detached && !menuOpen }

    private static var savedFloatOrigin: CGPoint? {
        guard let pair = UserDefaults.standard.array(forKey: "floatOrigin") as? [Double], pair.count == 2 else { return nil }
        return CGPoint(x: pair[0], y: pair[1])
    }

    /// The notch on the screen, where the floating reading flies from and to.
    var notchRect: CGRect {
        guard let screen = Self.screen else { return .zero }
        return CGRect(x: screen.frame.midX - notch.width / 2, y: screen.frame.maxY - notch.height,
                      width: notch.width, height: notch.height)
    }

    // MARK: Big

    /// Grows the island over most of the screen, on `page`.
    func open(_ page: Page) {
        hoverTimer?.invalidate()
        hoverTimer = nil
        menuOpen = false
        self.page = page
        openFilter = nil
        panel?.ignoresMouseEvents = false
        if !FloatCard.shared.focus() { panel?.makeKey() }
        // esc closes it (while something is read, the reading's own esc does; see AppDelegate).
        if bigKeys == nil {
            bigKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == UInt16(kVK_Escape), self?.isBig == true else { return event }
                self?.closeBig()
                return nil
            }
        }
    }

    /// The open items, of one project (or all).
    func openQuestions(_ root: String?) {
        open(.open)
        openFilter = root
    }

    /// Back to the notch. What is playing goes on.
    func closeBig() {
        page = nil
        if let bigKeys { NSEvent.removeMonitor(bigKeys) }
        bigKeys = nil
        panel?.resignKey()
        updateMouse()
    }

    // MARK: Menu

    func toggleMenu() {
        hoverTimer?.invalidate()
        menuOpen.toggle()
    }

    /// ⌥Space: the menu opens as if pointed at, and stays until ⌥Space again,
    /// esc, a click elsewhere, or the pointer passes over it and leaves.
    func toggleMenuFromKeyboard() {
        if isBig { return closeBig() }
        if menuOpen { return menuOpen = false }
        if reading && expanded && !detached { return toggleExpanded() }
        hoverTimer?.invalidate()
        hoverTimer = nil
        openedByKey = true
        menuOpen = true
        escapeKey = HotKeys.shared.register(kVK_Escape, 0) { [weak self] in self?.menuOpen = false }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpen = false }
        }
    }

    private func endKeyboardOpen() {
        openedByKey = false
        if let escapeKey { HotKeys.shared.unregister(escapeKey) }
        escapeKey = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    /// Lets the panel take typing (an answer, a comment).
    func focus() {
        if FloatCard.shared.focus() { return }
        panel?.makeKey()
    }

    // MARK: Window

    private func present() {
        guard let screen = Self.screen else { return }
        let left = screen.auxiliaryTopLeftArea?.width ?? 0
        let right = screen.auxiliaryTopRightArea?.width ?? 0
        if screen.safeAreaInsets.top > 0 {
            notch = CGSize(width: max(screen.frame.width - left - right, 120), height: screen.safeAreaInsets.top)
        } else {
            notch = CGSize(width: 190, height: max(screen.frame.maxY - screen.visibleFrame.maxY, 24))
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // A fixed, roomy window, so the shape can animate inside it; outside
        // the shape the clicks go through (see updateMouse).
        bigSize = CGSize(width: min(screen.frame.width * 0.86, 1500),
                         height: min(screen.frame.height * 0.84, 1000) - notch.height)
        let size = CGSize(width: max(Self.readingWidth + 80, bigSize.width + 60), height: screen.frame.height * 0.92)
        panel.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: false)
        panel.orderFrontRegardless()
        startTracking()
        if !shown { DispatchQueue.main.async { self.shown = true } }
    }

    fileprivate func report(size: CGSize) {
        islandSize = size
        updateMouse()
    }

    // MARK: Pointer: clicks only on the island, the menu opens on hover

    private func startTracking() {
        guard monitors.isEmpty else { return updateMouse() }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMouse() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.updateMouse()
            return event
        }) { monitors.append(local) }
        updateMouse()
    }

    var containsPointer: Bool {
        guard let panel, panel.isVisible, shown else { return false }
        let frame = panel.frame
        let island = CGRect(x: frame.midX - islandSize.width / 2, y: frame.maxY - islandSize.height,
                            width: islandSize.width, height: islandSize.height)
        return island.contains(NSEvent.mouseLocation)
    }

    private func updateMouse() {
        guard let panel, !FloatCard.shared.dragging else { return }
        let inside = containsPointer
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if isBig { return }
        hover(inside)
    }

    /// Pointing at the pill opens the menu after a moment; leaving closes it,
    /// unless you are typing in it.
    private func hover(_ inside: Bool) {
        if !inside { peekBlocked = false }
        if peekAvailable || peeking {
            return peek(inside)
        }
        if openedByKey && menuOpen {
            guard inside else { return }
            openedByKey = false
        }
        guard menuAvailable, inside != menuOpen else {
            hoverTimer?.invalidate()
            hoverTimer = nil
            return
        }
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: inside ? 0.15 : 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hoverTimer = nil
                guard self.menuAvailable else { return }
                if !inside, self.isBusy { return }
                self.menuOpen = inside
                if !inside { self.panel?.resignKey() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func peek(_ inside: Bool) {
        guard !peekBlocked, peekAvailable, inside != peeking else {
            hoverTimer?.invalidate()
            hoverTimer = nil
            if !peekAvailable && peeking { peeking = false }
            return
        }
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: inside ? 0.3 : 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hoverTimer = nil
                guard self.peekAvailable, !self.peekBlocked else { return }
                if !inside, self.isBusy { return }
                self.peeking = inside
                if !inside { self.panel?.resignKey() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func makePanel() -> NSPanel {
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // Above the menu bar, so it can sit in the notch.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: IslandView())
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }
}

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The black shape and what it shows: the band beside the notch, then the
/// reading or the menu.
private struct IslandView: View {
    @ObservedObject private var island = Island.shared
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var history = History.shared
    @ObservedObject private var agents = Agents.shared
    @ObservedObject private var items = Items.shared
    @ObservedObject private var settings = Settings.shared

    private let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)

    var body: some View {
        VStack(spacing: 0) {
            if island.shown {
                band
                if showsTicker {
                    // Folded while reading, in focus mode: the spoken word runs along under the notch, small.
                    FocusReading(width: width - 24, maxSize: 12, compact: true)
                        .padding(.bottom, 7)
                        .contentShape(Rectangle())
                        .onTapGesture { island.toggleExpanded() }
                        .transition(.opacity)
                    // Pictures, files and questions wait for a peek: folded, Yap only reads.
                }
                if showsBig {
                    BigView()
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    FoldHandle(draggable: false) { island.closeBig() }
                        .padding(.bottom, 2)
                        .transition(.opacity)
                } else if showsReading {
                    VStack(spacing: 0) {
                        ReadingView()
                        // Click to fold, drag to put the reading somewhere else.
                        FoldHandle(draggable: true) { island.toggleExpanded() }
                            .padding(.top, -12)
                            .padding(.bottom, 4)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                } else if showsMenu {
                    MenuView()
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                }
            }
        }
        .frame(width: width, alignment: .top)
        .frame(minHeight: island.notch.height, alignment: .top)
        .padding(.horizontal, ear)
        .background(NotchShape(ear: ear, radius: radius).fill(.black))
        .clipShape(NotchShape(ear: ear, radius: radius))
        .shadow(color: .black.opacity(open ? 0.4 : 0), radius: 18, y: 8)
        .background(GeometryReader { geometry in
            Color.clear.onAppear { island.report(size: geometry.size) }
                .onChange(of: geometry.size) { _, size in island.report(size: size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(spring, value: island.expanded)
        .animation(spring, value: island.peeking)
        .animation(spring, value: island.menuOpen)
        .animation(spring, value: island.reading)
        .animation(spring, value: island.shown)
        .animation(spring, value: island.isBig)
        .animation(spring, value: island.detached)
        .animation(spring, value: reader.visual?.id)
        .environment(\.colorScheme, .dark)
        .tint(.accent)
    }

    private var showsTicker: Bool {
        settings.focusMode && island.reading && !island.showsText && !island.isBig && !island.menuOpen
            && reader.isActive && !reader.chunkText.isEmpty
    }

    private var showsReading: Bool { island.reading && island.showsText && !island.isBig && !island.detached }
    private var showsMenu: Bool { island.menuOpen && island.menuAvailable }
    private var open: Bool { island.shown && (showsReading || showsMenu || showsBig) }
    /// The big view under the notch; moved away, it opens where the reading card is.
    private var showsBig: Bool { island.isBig && !island.detached }

    private var width: CGFloat {
        guard island.shown else { return island.notch.width }
        if showsBig { return island.bigSize.width }
        if showsReading { return Island.readingWidth }
        if showsMenu { return Island.menuWidth }
        return island.notch.width + 2 * side
    }

    private var side: CGFloat { 44 }
    private var ear: CGFloat { open ? 14 : 6 }
    private var radius: CGFloat { showsBig ? 30 : open ? 24 : 12 }

    /// The strip beside the notch: the mark left, what's going on right.
    private var band: some View {
        HStack(spacing: 0) {
            // Opened while reading: the controls sit here, beside the notch, not under the text.
            if showsReading && ReadingView.hasControls {
                NotchControls.Left()
                Spacer(minLength: island.notch.width)
                NotchControls.Right()
            } else {
                Group {
                    // A bot speaking shows up with its own face.
                    if reader.isActive, let bot = reader.current?.session?.bot, bot.image != nil {
                        BotAvatar(bot: bot, size: 20)
                    } else {
                        YapMark(size: 15, speaking: reader.isActive && !reader.isPaused && !reader.isLoading,
                                color: reader.isActive ? .accent : .white.opacity(0.85))
                    }
                }
                .frame(width: 24)
                Spacer(minLength: island.notch.width)
                status.frame(width: 24)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: island.notch.height)
        .contentShape(Rectangle())
        .onTapGesture {
            if island.isBig { island.closeBig() } else if island.reading { island.toggleExpanded() } else { island.toggleMenu() }
        }
    }

    @ViewBuilder private var status: some View {
        if island.isBig || (island.reading && island.showsText && !island.detached) {
            Image(systemName: "chevron.compact.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
        } else if reader.isLoading {
            ProgressView().controlSize(.mini)
        } else if reader.isPaused {
            Image(systemName: "pause.fill").font(.system(size: 10)).foregroundStyle(Color.accent)
        } else if let first = unheard.first {
            // Summaries not heard yet (other projects', or from while muted): how many, in the oldest one's color.
            count(unheard.count, color: Color.project(first.root))
        } else if !agents.waiting.isEmpty {
            count(agents.waiting.count, color: .waiting)
        } else if agents.sessions.values.contains(where: { $0.state == .working }) {
            WorkingDot()
        } else if !items.open.isEmpty {
            count(items.open.count, color: .white.opacity(0.7))
        }
    }

    private var unheard: [History.Entry] {
        history.entries.filter { !$0.heard && !(reader.isActive && reader.current?.historyID == $0.id) }
    }

    private func count(_ n: Int, color: Color) -> some View {
        Text("\(n)")
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(.black)
            .frame(minWidth: 16, minHeight: 16)
            .background(color, in: Capsule())
    }
}

/// A slowly breathing dot: some session is working.
struct WorkingDot: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Circle()
                .fill(Color.accent)
                .frame(width: 6, height: 6)
                .opacity(0.35 + 0.65 * (0.5 + 0.5 * sin(t * 3)))
        }
    }
}
