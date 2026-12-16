import SwiftUI

/// A small picture a session describes in one show: line and Yap draws itself,
/// for a flow, who sends what to whom, or a before and after:
///
///     show: flow Formular -> Passwort prüfen -> Token -> Dashboard
///     show: seq Browser > Server: Passwort; Server > Datenbank: Hash prüfen; Server > Browser: Cookie
///     show: vs Vorher: jede Anfrage fragt die DB | Nachher: Token im Cookie
///
/// Later `show: step 2` lines light up its parts with what is said; a line that jumps
/// ahead (step 1, then step 3) lights all the parts it passes.
struct Diagram: Equatable {
    enum Kind: String { case flow, seq, vs }
    struct Message: Equatable { var from: Int; var to: Int; var label: String }

    var kind: Kind
    /// flow: the steps; vs: the sides' titles; seq: the actors.
    var parts: [String]
    /// vs: what each side says.
    var details: [String] = []
    /// seq: the messages, in order.
    var messages: [Message] = []

    /// How many parts a step can light up.
    var count: Int { kind == .seq ? messages.count : parts.count }

    static let maxParts = 7

    static func parse(_ source: String) -> Diagram? {
        let source = source.trimmingCharacters(in: .whitespaces)
        guard let space = source.firstIndex(where: \.isWhitespace),
              let kind = Kind(rawValue: source[..<space].lowercased()) else { return nil }
        let rest = String(source[space...]).trimmingCharacters(in: .whitespaces)
        switch kind {
        case .flow:
            let steps = rest.components(separatedBy: "->").flatMap { $0.components(separatedBy: "→") }
                .map(clean).filter { !$0.isEmpty }
            guard steps.count >= 2 else { return nil }
            return Diagram(kind: .flow, parts: Array(steps.prefix(maxParts)))
        case .seq:
            var actors: [String] = []
            var messages: [Message] = []
            func actor(_ name: String) -> Int {
                if let i = actors.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return i }
                actors.append(name)
                return actors.count - 1
            }
            for line in rest.components(separatedBy: ";") {
                guard let match = line.range(of: #"^\s*(.+?)\s*(?:->|→|>)\s*(.+?)\s*:\s*(.+?)\s*$"#, options: .regularExpression)
                else { continue }
                let text = String(line[match])
                guard let arrow = text.range(of: #"\s*(?:->|→|>)\s*"#, options: .regularExpression),
                      let colon = text[arrow.upperBound...].firstIndex(of: ":") else { continue }
                let from = clean(String(text[..<arrow.lowerBound]))
                let to = clean(String(text[arrow.upperBound..<colon]))
                let label = clean(String(text[text.index(after: colon)...]))
                guard !from.isEmpty, !to.isEmpty else { continue }
                let a = actor(from), b = actor(to)
                guard actors.count <= 4 else { break }
                messages.append(Message(from: a, to: b, label: label))
            }
            guard !messages.isEmpty, actors.count >= 2 else { return nil }
            return Diagram(kind: .seq, parts: Array(actors.prefix(4)), messages: Array(messages.prefix(maxParts - 1)))
        case .vs:
            let sides = rest.components(separatedBy: "|").map(clean).filter { !$0.isEmpty }
            guard sides.count >= 2 else { return nil }
            var titles: [String] = [], details: [String] = []
            for side in sides.prefix(3) {
                if let colon = side.firstIndex(of: ":") {
                    titles.append(clean(String(side[..<colon])))
                    details.append(clean(String(side[side.index(after: colon)...])))
                } else {
                    titles.append(side)
                    details.append("")
                }
            }
            return Diagram(kind: .vs, parts: titles, details: details)
        }
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "`\"'*")))
    }
}

/// Where a part stands while the steps go by.
private enum PartState {
    /// No steps: everything plain.
    case plain, done, now, coming

    /// Parts `from` through `step` are lit: what the line being spoken is about.
    init(_ index: Int, step: Int?, from: Int?) {
        guard let step else { self = .plain; return }
        let part = index + 1, first = min(from ?? step, step)
        self = part < first ? .done : part <= step ? .now : .coming
    }

    var text: Color {
        switch self {
        case .now: .black
        case .plain, .done: .white.opacity(0.85)
        case .coming: .white.opacity(0.3)
        }
    }

    var fill: Color {
        switch self {
        case .now: .accent
        case .plain: Color.white.opacity(0.1)
        case .done: Color.accent.opacity(0.16)
        case .coming: Color.white.opacity(0.04)
        }
    }

    var line: Color {
        switch self {
        case .now: .accent
        case .done: Color.accent.opacity(0.55)
        case .plain: .white.opacity(0.35)
        case .coming: .white.opacity(0.12)
        }
    }
}

struct DiagramView: View {
    let diagram: Diagram
    /// The part lit up now (from 1); nil shows all alike.
    let step: Int?
    /// The first part lit with it, when one line is about several.
    var from: Int? = nil

    var body: some View {
        Group {
            switch diagram.kind {
            case .flow: flow
            case .seq: sequence
            case .vs: versus
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: step)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: from)
    }

    // MARK: flow

    /// Side by side when it is short, else down the page.
    private var flow: some View {
        let across = diagram.parts.count <= 4 && diagram.parts.allSatisfy { $0.count <= 18 }
        return Group {
            if across {
                HStack(spacing: 6) {
                    ForEach(Array(diagram.parts.enumerated()), id: \.offset) { index, part in
                        if index > 0 { arrow(PartState(index, step: step, from: from), vertical: false) }
                        node(part, PartState(index, step: step, from: from))
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(diagram.parts.enumerated()), id: \.offset) { index, part in
                        if index > 0 { arrow(PartState(index, step: step, from: from), vertical: true).padding(.leading, 14) }
                        node(part, PartState(index, step: step, from: from))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 4)
    }

    private func node(_ text: String, _ state: PartState, number: Int? = nil) -> some View {
        HStack(spacing: 7) {
            if let number {
                Text("\(number)").font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(state == .now ? Color.black.opacity(0.6) : .white.opacity(0.4))
            }
            Text(text).font(.system(size: 12.5, weight: state == .now ? .semibold : .medium))
                .lineLimit(2).multilineTextAlignment(.center)
        }
        .foregroundStyle(state.text)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(state.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(state == .coming ? Color.white.opacity(0.12) : .clear, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        .scaleEffect(state == .now ? 1.05 : 1)
        .shadow(color: state == .now ? Color.accent.opacity(0.45) : .clear, radius: 10)
    }

    private func arrow(_ state: PartState, vertical: Bool) -> some View {
        Image(systemName: vertical ? "arrow.down" : "arrow.right")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(state == .coming ? Color.white.opacity(0.15) : state == .plain ? .white.opacity(0.4) : Color.accent)
    }

    // MARK: seq

    private var sequence: some View {
        let actors = diagram.parts
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(actors.enumerated()), id: \.offset) { _, actor in
                    Text(actor).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Color.white.opacity(0.1), in: Capsule())
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            ForEach(Array(diagram.messages.enumerated()), id: \.offset) { index, message in
                MessageRow(message: message, actors: actors.count, state: PartState(index, step: step, from: from))
            }
        }
        .padding(.vertical, 4)
    }

    private struct MessageRow: View {
        let message: Diagram.Message
        let actors: Int
        let state: PartState

        var body: some View {
            GeometryReader { geometry in
                let column = geometry.size.width / CGFloat(actors)
                let x = { (i: Int) in column * (CGFloat(i) + 0.5) }
                let y = geometry.size.height - 9
                ZStack(alignment: .topLeading) {
                    // The lifelines.
                    ForEach(0..<actors, id: \.self) { i in
                        Path { path in
                            path.move(to: CGPoint(x: x(i), y: 0))
                            path.addLine(to: CGPoint(x: x(i), y: geometry.size.height))
                        }
                        .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    let from = x(message.from), to = message.from == message.to ? x(message.from) + column * 0.4 : x(message.to)
                    Path { path in
                        path.move(to: CGPoint(x: from, y: y))
                        path.addLine(to: CGPoint(x: to, y: y))
                        let tip: CGFloat = to >= from ? -6 : 6
                        path.move(to: CGPoint(x: to + tip, y: y - 4))
                        path.addLine(to: CGPoint(x: to, y: y))
                        path.addLine(to: CGPoint(x: to + tip, y: y + 4))
                    }
                    .stroke(state.line, style: StrokeStyle(lineWidth: state == .now ? 2 : 1.4, lineCap: .round, lineJoin: .round))
                    Text(message.label)
                        .font(.system(size: 11.5, weight: state == .now ? .semibold : .regular))
                        .foregroundStyle(state == .now ? Color.accent : state.text)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: max(abs(to - from), column) + 20)
                        .position(x: (from + to) / 2, y: y - 12)
                }
            }
            .frame(height: 36)
            .shadow(color: state == .now ? Color.accent.opacity(0.35) : .clear, radius: 6)
        }
    }

    // MARK: vs

    private var versus: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(diagram.parts.enumerated()), id: \.offset) { index, title in
                let state = PartState(index, step: step, from: from)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 11, weight: .bold)).textCase(.uppercase)
                        .foregroundStyle(state == .now ? Color.black.opacity(0.65) : .white.opacity(0.5))
                    Text(diagram.details[index]).font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(state.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(state.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .scaleEffect(state == .now ? 1.02 : 1)
                if index < diagram.parts.count - 1 {
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.3)).padding(.top, 18)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
