import AppKit
import SwiftUI

/// The reading, pulled away from the notch to a place of your own.
///
/// - Drag the handle under the text (or the bar on top of the floating card)
///   and the card follows the pointer; let go near the notch and it docks again.
/// - The notch stays home: a click on it folds the card in and out, and a
///   black shape flies between notch and card, so you see where it opens.
/// - Where it sits is kept for the next reading.
@MainActor
final class FloatCard: ObservableObject {
    static let shared = FloatCard()

    /// Size of the card, as SwiftUI laid it out.
    @Published private(set) var size = CGSize(width: Island.readingWidth, height: 240)
    private(set) var dragging = false

    private var panel: NSPanel?
    private var sky: NSPanel?
    private var flightToken: UUID?
    private var visible = false
    /// The card's top-left corner while it is dragged (screen coordinates).
    private var live: CGPoint?
    private var startMouse: CGPoint = .zero
    private var startOrigin: CGPoint = .zero
    private var monitors: [Any] = []
    /// The next show comes from a drag: no flight from the notch.
    private var quiet = false

    private var island: Island { Island.shared }

    // MARK: Showing

    /// Shows or hides the card for what the island is doing now.
    func sync() {
        // Moved away from the notch, the big view opens there too.
        let want = island.shown && island.detached && (island.isBig || island.reading && island.expanded)
        if want && !visible {
            show(fly: !quiet)
        } else if !want && visible {
            // Folded: back into the notch. Docked or stopped: just gone.
            hide(fly: island.detached)
        } else if want {
            place()
        }
        quiet = false
    }

    private func show(fly: Bool) {
        visible = true
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place()
        guard fly else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        // The mark flies out of the notch and lands on the card's grip; the card fades in as it arrives.
        let card = panel.frame
        let duration = flight(from: CGPoint(x: island.notchRect.midX, y: island.notchRect.midY),
                              to: CGPoint(x: card.midX, y: card.maxY - 19), outward: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.72) { [weak self] in
            guard let self, self.visible else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func hide(fly: Bool) {
        visible = false
        guard let panel else { return }
        if panel.isKeyWindow { panel.resignKey() }
        guard fly, panel.isVisible else {
            panel.orderOut(nil)
            return
        }
        let card = panel.frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.visible else { return }
                panel.orderOut(nil)
            }
        })
        // The card folds into the mark, and the mark flies home into the notch.
        flight(from: CGPoint(x: card.midX, y: card.maxY - 19),
               to: CGPoint(x: island.notchRect.midX, y: island.notchRect.midY), outward: false)
    }

    /// The card at its place, as big as its content.
    private func place() {
        guard let panel, let screen = Island.screen else { return }
        let origin = shown(live ?? island.floatOrigin ?? .zero, on: screen)
        panel.setFrame(CGRect(x: origin.x, y: origin.y - size.height, width: size.width, height: size.height),
                       display: true)
    }

    fileprivate func report(size: CGSize) {
        guard size.width > 0, size.height > 0, size != self.size else { return }
        self.size = size
        if visible { place() }
    }

    var containsPointer: Bool {
        guard visible, let panel, panel.isVisible else { return false }
        return panel.frame.contains(NSEvent.mouseLocation)
    }

    /// Lets the card take typing.
    func focus() -> Bool {
        guard visible, let panel else { return false }
        panel.makeKey()
        return true
    }

    // MARK: The flight between notch and card

    /// Yap's mark flies along a soft arc between two points (screen coordinates),
    /// with a fading trail behind it. Returns how long it takes.
    @discardableResult
    private func flight(from start: CGPoint, to end: CGPoint, outward: Bool) -> TimeInterval {
        guard let screen = Island.screen else { return 0 }
        let sky = self.sky ?? makeSky()
        self.sky = sky
        sky.setFrame(screen.frame, display: false)
        sky.orderFrontRegardless()
        guard let root = sky.contentView?.layer else { return 0 }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }

        let a = CGPoint(x: start.x - screen.frame.minX, y: start.y - screen.frame.minY)
        let b = CGPoint(x: end.x - screen.frame.minX, y: end.y - screen.frame.minY)
        let distance = hypot(b.x - a.x, b.y - a.y)
        let duration = min(0.78, 0.5 + Double(distance) / 5000)
        // Bend the path sideways a little, so it swings rather than slides.
        let side: CGFloat = b.x >= a.x ? 1 : -1
        let control = CGPoint(x: (a.x + b.x) / 2 + side * distance * 0.18, y: (a.y + b.y) / 2 + distance * 0.22)
        let path = CGMutablePath()
        path.move(to: a)
        path.addQuadCurve(to: b, control: control)

        let ease = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.15, 1)
        let image = Self.markImage
        let scales: [CGFloat] = outward ? [0.35, 1.2, 1.0, 0.9] : [0.9, 1.15, 0.8, 0.3]
        let fades: [Float] = outward ? [0, 1, 1, 0] : [0, 1, 1, 0]
        // The trail first, the mark on top.
        for (i, strength) in [Float(0.08), 0.16, 0.28, 0.45, 1].enumerated() {
            let echo = 4 - i
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = 2
            layer.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
            layer.position = b
            layer.opacity = 0
            root.addSublayer(layer)

            let move = CAKeyframeAnimation(keyPath: "position")
            move.path = path
            move.timingFunctions = [ease]
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.values = scales.map { $0 * (1 - CGFloat(echo) * 0.08) }
            scale.keyTimes = [0, 0.35, 0.85, 1]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = fades.map { $0 * strength }
            fade.keyTimes = [0, 0.12, 0.82, 1]
            let group = CAAnimationGroup()
            group.animations = [move, scale, fade]
            group.duration = duration
            group.beginTime = CACurrentMediaTime() + Double(echo) * 0.03
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "flight")
        }
        let token = UUID()
        flightToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.2) { [weak self] in
            guard let self, self.flightToken == token else { return }
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            sky.orderOut(nil)
        }
        return duration
    }

    /// The mark in its little black coin, drawn once.
    private static let markImage: CGImage? = {
        let coin = ZStack {
            Circle().fill(Color.black)
            Circle().strokeBorder(Color.accent.opacity(0.75), lineWidth: 1.5)
            YapMark(size: 20, speaking: false, color: .accent)
        }
        .frame(width: 40, height: 40)
        .padding(2)
        let renderer = ImageRenderer(content: coin)
        renderer.scale = 2
        return renderer.cgImage
    }()

    // MARK: Dragging

    /// Starts moving the card with the pointer; out of the notch if it sits there.
    func beginDrag() {
        guard !dragging, let screen = Island.screen else { return }
        dragging = true
        startMouse = NSEvent.mouseLocation
        if let origin = island.floatOrigin {
            startOrigin = origin
        } else {
            // The text under the notch becomes the card, right where it is.
            startOrigin = CGPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - island.notch.height + 6)
            live = startOrigin
            quiet = true
            island.floatOrigin = startOrigin
        }
        live = startOrigin
        let events: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.drag(event.type)
            return event
        }) { monitors.append(local) }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.drag(event.type) }
        }) { monitors.append(global) }
    }

    private func drag(_ type: NSEvent.EventType) {
        guard dragging else { return }
        if type == .leftMouseUp { return endDrag() }
        let mouse = NSEvent.mouseLocation
        live = CGPoint(x: startOrigin.x + mouse.x - startMouse.x, y: startOrigin.y + mouse.y - startMouse.y)
        place()
    }

    private func endDrag() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        dragging = false
        guard let screen = Island.screen, let origin = live else { return }
        live = nil
        let placed = shown(origin, on: screen)
        // Let go at the notch: it docks again.
        let nearTop = screen.frame.maxY - placed.y < island.notch.height + 50
        let centered = abs(placed.x + size.width / 2 - screen.frame.midX) < 180
        if nearTop && centered {
            island.floatOrigin = nil
        } else {
            // Kept as where the reading card's corner goes; the big view centers on the same spot.
            island.floatOrigin = CGPoint(x: placed.x + size.width / 2 - Island.readingWidth / 2, y: placed.y)
        }
    }

    /// Where the card shows for the reading card's corner: the big view
    /// centered on the same spot, both kept on the screen.
    private func shown(_ origin: CGPoint, on screen: NSScreen) -> CGPoint {
        clamp(CGPoint(x: origin.x + Island.readingWidth / 2 - size.width / 2, y: origin.y), size: size, on: screen)
    }

    /// Back under the notch.
    func dock() {
        island.floatOrigin = nil
    }

    private func clamp(_ origin: CGPoint, size: CGSize, on screen: NSScreen) -> CGPoint {
        let frame = screen.frame
        let x = min(max(origin.x, frame.minX + 4), frame.maxX - size.width - 4)
        let y = min(max(origin.y, frame.minY + min(size.height, frame.height)), frame.maxY)
        return CGPoint(x: x, y: y)
    }

    // MARK: Windows

    private func makePanel() -> NSPanel {
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // Under the island, so the menu at the notch opens over it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: FloatView())
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    /// A clear window over the whole screen that the mark flies across.
    private func makeSky() -> NSPanel {
        let sky = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        sky.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        sky.backgroundColor = .clear
        sky.isOpaque = false
        sky.hasShadow = false
        sky.ignoresMouseEvents = true
        sky.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.shadowColor = NSColor.black.cgColor
        view.layer?.shadowOpacity = 0.35
        view.layer?.shadowRadius = 8
        view.layer?.shadowOffset = CGSize(width: 0, height: -3)
        sky.contentView = view
        return sky
    }
}

/// The floating card: the controls on top (they sit beside the notch when docked),
/// the reading, and the handle to fold or move it.
struct FloatView: View {
    @ObservedObject private var reader = Reader.shared
    @ObservedObject private var island = Island.shared

    var body: some View {
        VStack(spacing: 0) {
            if island.isBig {
                BigView()
                FoldHandle(draggable: true) { island.closeBig() }
                    .padding(.bottom, 2)
            } else {
                bar
                ReadingView()
                FoldHandle(draggable: true) { island.toggleExpanded() }
                    .padding(.top, -10)
                    .padding(.bottom, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.black))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.09)))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .environment(\.colorScheme, .dark)
        .tint(.accent)
        .fixedSize()
        .background(GeometryReader { geometry in
            Color.clear.onAppear { FloatCard.shared.report(size: geometry.size) }
                .onChange(of: geometry.size) { _, size in FloatCard.shared.report(size: size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Controls, a grip to drag by, and the way back to the notch.
    private var bar: some View {
        HStack(spacing: 6) {
            if ReadingView.hasControls { NotchControls.Left() }
            Spacer(minLength: 8)
            Capsule().fill(Color.white.opacity(0.22)).frame(width: 36, height: 5)
            Spacer(minLength: 8)
            if ReadingView.hasControls { NotchControls.Right() }
            Button { FloatCard.shared.dock() } label: {
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Zurück an die Notch")
        }
        .padding(.horizontal, 10)
        .frame(width: Island.readingWidth, height: 38)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3).onChanged { _ in FloatCard.shared.beginDrag() })
        .onHover { inside in if inside { NSCursor.openHand.set() } else { NSCursor.arrow.set() } }
    }
}

/// The handle under what folds out of the notch: a click folds it in,
/// dragging it (where it can) moves the reading somewhere else.
struct FoldHandle: View {
    var draggable: Bool
    var fold: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.compact.up")
                .font(.system(size: 17, weight: .semibold))
            if hovering {
                Text(draggable ? "Einklappen · ziehen zum Verschieben" : "Einklappen")
                    .font(.system(size: 10.5, weight: .medium))
                    .transition(.opacity)
            }
        }
        .foregroundStyle(.white.opacity(hovering ? 0.8 : 0.35))
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovering = inside }
        }
        .onTapGesture(perform: fold)
        .gesture(DragGesture(minimumDistance: 4).onChanged { _ in if draggable { FloatCard.shared.beginDrag() } })
        .help(draggable ? "Klick: einklappen. Ziehen: woanders hinstellen" : "Einklappen (esc)")
    }
}
