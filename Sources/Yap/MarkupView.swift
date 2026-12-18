import SwiftUI

/// A text in its blocks, as it is read: headings, lists, tables as a grid, code.
/// What is being spoken (a sentence, a list item, a table row) is bright, the rest
/// dimmed; the word is underlaid where the spoken text is the text as written.
struct MarkupView: View, Equatable {
    let markup: Markup
    var active: NSRange?
    var word: NSRange?
    var thinking = false

    static func == (a: MarkupView, b: MarkupView) -> Bool {
        a.markup.id == b.markup.id && a.active == b.active && a.word == b.word && a.thinking == b.thinking
    }

    /// Up to this many columns a table is a grid; wider ones are shown row by row, as cards.
    static let gridColumns = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(markup.blocks) { block in
                view(for: block).id(Self.anchor(block, active: nil))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(thinking ? 0.8 : 1)
        .italic(thinking)
    }

    /// Where to scroll for a spot: its block, or in a table its row.
    static func anchor(_ block: Markup.Block, active: NSRange?) -> String {
        if let active, case .table(_, let rows) = block.kind,
           let row = rows.firstIndex(where: { NSIntersectionRange($0.range, active).length > 0 }) {
            return "b\(block.id)r\(row)"
        }
        return "b\(block.id)"
    }

    static func anchor(in markup: Markup, at active: NSRange?) -> String? {
        guard let active else { return nil }
        return markup.blocks.first { NSIntersectionRange($0.range, active).length > 0 || NSLocationInRange(active.location, $0.range) }
            .map { anchor($0, active: active) }
    }

    @ViewBuilder
    private func view(for block: Markup.Block) -> some View {
        switch block.kind {
        case .paragraph(let span):
            text(span, size: 15)
        case .heading(let level, let span):
            text(span, size: level <= 2 ? 16 : 15, weight: .semibold)
        case .quote(let span):
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(Color.white.opacity(0.2)).frame(width: 3)
                text(span, size: 14)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(item.number ?? "•")
                            .font(.system(size: item.number == nil ? 15 : 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accent.opacity(lit(item.range) ? 1 : 0.55))
                            .frame(minWidth: 12, alignment: .trailing)
                        text(item.content, size: 15)
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }
        case .table(let header, let rows):
            let columns = max(header?.cells.count ?? 0, rows.map(\.cells.count).max() ?? 0)
            if columns <= Self.gridColumns {
                grid(block, header: header, rows: rows, columns: columns)
            } else {
                cards(block, header: header, rows: rows)
            }
        case .code(let code):
            Text(code)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(12)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .rule:
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
        }
    }

    // MARK: Tables

    private func grid(_ block: Markup.Block, header: Markup.Row?, rows: [Markup.Row], columns: Int) -> some View {
        let numeric = (0..<columns).map { k in
            let values = rows.compactMap { k < $0.cells.count ? $0.cells[k].text : nil }.filter { !$0.isEmpty }
            return !values.isEmpty && values.allSatisfy(Self.isNumber)
        }
        return Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            if let header {
                GridRow {
                    ForEach(0..<columns, id: \.self) { k in
                        cell(k < header.cells.count ? header.cells[k] : nil, size: 11, weight: .semibold, color: .white.opacity(0.45),
                             trailing: numeric[k])
                    }
                }
                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                let on = lit(row.range)
                GridRow {
                    ForEach(0..<columns, id: \.self) { k in
                        cell(k < row.cells.count ? row.cells[k] : nil, size: 13, weight: k == 0 ? .medium : .regular,
                             color: color(on), trailing: numeric[k])
                            // A plain rectangle: the cells of a row join into one band.
                            .background { Rectangle().fill(on ? Color.accent.opacity(0.14) : .clear) }
                    }
                }
                .id("b\(block.id)r\(r)")
                if r + 1 < rows.count {
                    Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func cell(_ span: Markup.Span?, size: CGFloat, weight: Font.Weight, color: Color, trailing: Bool) -> some View {
        Text(span.map { attributed($0, base: color) } ?? AttributedString(" "))
            .font(.system(size: size, weight: weight).monospacedDigit())
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: trailing ? .trailing : .leading)
    }

    /// A wide table: each row a card, its first cell on top, the others with their column's name.
    private func cards(_ block: Markup.Block, header: Markup.Row?, rows: [Markup.Row]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                let on = lit(row.range)
                VStack(alignment: .leading, spacing: 2) {
                    if let first = row.cells.first {
                        Text(attributed(first, base: color(on))).font(.system(size: 13, weight: .semibold))
                    }
                    ForEach(Array(row.cells.enumerated().dropFirst()), id: \.offset) { k, value in
                        if !value.text.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let name = header.flatMap({ k < $0.cells.count ? $0.cells[k] : nil }) {
                                    Text(Inline(name).string).font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                                Text(attributed(value, base: color(on))).font(.system(size: 13))
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(on ? Color.accent.opacity(0.14) : Color.white.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .id("b\(block.id)r\(r)")
            }
        }
    }

    private static func isNumber(_ text: String) -> Bool {
        text.range(of: #"^[-+]?[\d'’.,\s]*\d[\d'’.,\s–-]*(%|CHF|EUR|€|\$|Fr\.|h|min|s|ms|MB|GB|kB)?$"#,
                   options: .regularExpression) != nil
    }

    // MARK: Text

    private func text(_ span: Markup.Span, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        Text(attributed(span, base: color(false)))
            .font(.system(size: size, weight: weight))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dims: Bool { active != nil }

    private func color(_ on: Bool) -> Color {
        on || !dims ? .white.opacity(dims ? 1 : 0.85) : .white.opacity(0.38)
    }

    private func lit(_ range: NSRange) -> Bool {
        guard let active else { return false }
        return NSIntersectionRange(range, active).length > 0
    }

    /// The span with its inline styles; the spoken part bright, the word underlaid.
    private func attributed(_ span: Markup.Span, base: Color) -> AttributedString {
        let inline = Inline(span)
        var result = AttributedString()
        for run in inline.runs {
            var part = AttributedString(run.text)
            switch run.style {
            case .plain: break
            case .bold: part.inlinePresentationIntent = .stronglyEmphasized
            case .italic: part.inlinePresentationIntent = .emphasized
            case .strike: part.strikethroughStyle = .single
            case .code:
                part.font = .system(size: 13, design: .monospaced)
                part.backgroundColor = Color.white.opacity(0.08)
            case .link: part.underlineStyle = .single
            }
            result += part
        }
        result.foregroundColor = base
        let ns = NSRange(location: 0, length: (inline.string as NSString).length)
        func range(_ source: NSRange?) -> Range<AttributedString.Index>? {
            guard let source, let shown = inline.shown(NSIntersectionRange(source, span.range)),
                  NSMaxRange(shown) <= ns.length else { return nil }
            return Range(shown, in: result)
        }
        if let active, NSIntersectionRange(active, span.range).length > 0, let r = range(active) {
            result[r].foregroundColor = .white
        }
        if let r = range(word) { result[r].backgroundColor = Color.accent.opacity(0.28) }
        return result
    }
}

/// The reading's text in the island: as long as it is, up to a height, then it scrolls
/// and keeps what is being read in view.
struct ReadingPreview: View {
    @ObservedObject private var reader = Reader.shared
    @State private var height: CGFloat = 0
    /// Scrolled to the last line: nothing hides under a fade.
    @State private var atEnd = true
    static let maxHeight: CGFloat = 300

    var body: some View {
        if let markup = reader.markup {
            let anchor = MarkupView.anchor(in: markup, at: reader.sourceRange)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    MarkupView(markup: markup, active: reader.sourceRange, word: reader.sourceWord,
                               thinking: reader.current?.kind == .along(thinking: true))
                        // The reader changes 30 times a second (progress); the text only when a word or sentence does.
                        .equatable()
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: HeightKey.self, value: geometry.size.height)
                        })
                }
                .scrollIndicators(.never)
                .frame(height: min(max(height, 20), Self.maxHeight))
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 4
                } action: { _, end in atEnd = end }
                .onPreferenceChange(HeightKey.self) { height = $0 }
                .onChange(of: anchor) { _, anchor in
                    guard let anchor, height > Self.maxHeight else { return }
                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(anchor, anchor: .center) }
                }
            }
            // The bottom fades only while more text waits below; at the end the last lines show clearly.
            .mask(LinearGradient(stops: height > Self.maxHeight && !atEnd
                                 ? [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)]
                                 : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
    }

    private struct HeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}
