import AppKit
import SwiftUI

/// Yap's look: the black of the notch, white text in three strengths, and one
/// accent (a cool mint) for what is happening now. Orange only for "waiting for you".
extension NSColor {
    static let yapAccent = NSColor(srgbRed: 0.45, green: 0.93, blue: 0.80, alpha: 1)
}

extension Color {
    static let accent = Color(nsColor: .yapAccent)

    /// A project's own color, the same every time, so projects are told apart at a glance.
    static func project(_ key: String) -> Color {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        let hues: [Double] = [0.58, 0.08, 0.83, 0.13, 0.95, 0.48, 0.70, 0.33]
        return Color(hue: hues[Int(hash % UInt64(hues.count))], saturation: 0.55, brightness: 0.95)
    }
    static let waiting = Color(red: 1.0, green: 0.62, blue: 0.25)
    static let surface = Color.white.opacity(0.07)
    static let surfaceHover = Color.white.opacity(0.12)
}

/// Yap's mark: five bars of a sound wave. Still at rest, moving while it speaks.
struct YapMark: View {
    var size: CGFloat = 14
    var speaking = false
    var color: Color = .white

    private static let rest: [CGFloat] = [0.35, 0.7, 1.0, 0.6, 0.3]

    var body: some View {
        if speaking {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                bars { i in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let phase = t * 6.5 + Double(i) * 1.1
                    return 0.3 + 0.7 * CGFloat(abs(sin(phase) * cos(phase * 0.47)))
                }
            }
        } else {
            bars { Self.rest[$0] }
        }
    }

    private func bars(_ level: @escaping (Int) -> CGFloat) -> some View {
        HStack(alignment: .center, spacing: size * 0.09) {
            ForEach(0..<5, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: size * 0.12, height: max(size * level(i), size * 0.12))
            }
        }
        .frame(width: size, height: size)
    }
}

/// Flat along the top of the screen with small outward curves there, like the
/// notch itself, and round at the bottom.
struct NotchShape: Shape {
    var ear: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, radius) }
        set { ear = newValue.first; radius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(radius, rect.height / 2, (rect.width - 2 * ear) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
                          control: CGPoint(x: rect.minX + ear, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear + radius, y: rect.maxY),
                          control: CGPoint(x: rect.minX + ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear - radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - ear, y: rect.maxY - radius),
                          control: CGPoint(x: rect.maxX - ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                          control: CGPoint(x: rect.maxX - ear, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// A quiet button: text or symbol on a faint surface that lights up on hover.
struct QuietButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(prominent ? Color.black : .white)
                .background(prominent ? Color.accent.opacity(hovering ? 1 : 0.9) : (hovering ? Color.surfaceHover : Color.surface),
                            in: Capsule())
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

/// Tracks the pointer over its content.
struct Hover<Content: View>: View {
    @State private var hovering = false
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(hovering).onHover { hovering = $0 }
    }
}

/// A small caption above a section.
struct SectionLabel: View {
    let text: String
    var trailing: String?

    var body: some View {
        HStack {
            Text(text.uppercased())
            Spacer()
            if let trailing { Text(trailing) }
        }
        .font(.system(size: 10, weight: .semibold))
        .kerning(0.6)
        .foregroundStyle(.white.opacity(0.4))
    }
}

/// A keyboard shortcut drawn as key caps.
struct KeyCaps: View {
    let keys: [String]
    init(_ keys: String...) { self.keys = keys }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .frame(minWidth: 16)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .foregroundStyle(.white.opacity(0.5))
        .fixedSize()
    }
}
