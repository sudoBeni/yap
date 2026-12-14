import Foundation

/// Markdown as agents write it, in blocks: paragraphs, headings, lists, tables,
/// quotes and code. Every part keeps where it sits in the text, so the voice
/// (which speaks pieces of that text) and the preview (which shows the blocks)
/// can point at the same spot.
///
/// Lenient on purpose: a table without its rule row (older history entries lost it)
/// is still a table, and plain text (marked in a PDF) is just paragraphs.
struct Markup {
    /// A piece of inline Markdown and where it sits in the text.
    struct Span {
        let range: NSRange
        let text: String
    }

    struct Row {
        let range: NSRange
        let cells: [Span]
    }

    struct Item {
        /// The whole item, marker included ("1." is spoken, a bullet isn't).
        let range: NSRange
        let depth: Int
        /// "1." for a numbered item, nil for a bullet.
        let number: String?
        let content: Span
    }

    enum Kind {
        case paragraph(Span)
        case heading(level: Int, Span)
        case quote(Span)
        case list([Item])
        case table(header: Row?, rows: [Row])
        case code(String)
        case rule
    }

    struct Block: Identifiable {
        let id: Int
        let range: NSRange
        let kind: Kind
    }

    let blocks: [Block]
    /// Tells one parse from another (views redraw only when it, or what is lit, changes).
    let id = UUID()

    /// - Parameter start: where the Markdown begins (what comes before, like "Aus Yap.", is left out).
    init(_ text: String, from start: Int = 0) {
        let lines = Self.lines(of: text as NSString, from: start)
        var blocks: [Block] = []
        var i = 0
        func add(_ first: Int, _ last: Int, _ kind: Kind) {
            let range = NSRange(location: lines[first].range.location,
                                length: NSMaxRange(lines[last].range) - lines[first].range.location)
            blocks.append(Block(id: blocks.count, range: range, kind: kind))
        }

        while i < lines.count {
            let line = lines[i]
            if line.isBlank { i += 1; continue }
            let first = i

            if line.matches(Self.fence) {
                i += 1
                var code: [String] = []
                while i < lines.count, !lines[i].matches(Self.fence) { code.append(lines[i].text); i += 1 }
                add(first, min(i, lines.count - 1), .code(code.joined(separator: "\n")))
                i += 1
                continue
            }
            if Self.startsTable(lines, at: i) {
                let (header, rows, last) = Self.table(lines, from: i)
                add(first, last, .table(header: header, rows: rows))
                i = last + 1
                continue
            }
            if let heading = line.match(Self.heading) {
                let level = heading.range(at: 1).length
                add(first, first, .heading(level: level, line.span(heading.range(at: 2))))
                i += 1
                continue
            }
            if line.matches(Self.rule) {
                add(first, first, .rule)
                i += 1
                continue
            }
            if line.match(Self.listItem) != nil {
                let (items, last) = Self.list(lines, from: i, in: text as NSString)
                add(first, last, .list(items))
                i = last + 1
                continue
            }
            if line.match(Self.quote) != nil {
                while i + 1 < lines.count, lines[i + 1].match(Self.quote) != nil { i += 1 }
                let content = lines[first].match(Self.quote)!.range(at: 1)
                let start = lines[first].range.location + content.location
                let range = NSRange(location: start, length: NSMaxRange(lines[i].range) - start)
                add(first, i, .quote(Span(range: range, text: (text as NSString).substring(with: range))))
                i += 1
                continue
            }
            // A paragraph: up to a blank line or the start of another block.
            while i + 1 < lines.count, !lines[i + 1].isBlank, !Self.startsBlock(lines, at: i + 1) { i += 1 }
            let range = NSRange(location: lines[first].trimmed.location,
                                length: NSMaxRange(lines[i].range) - lines[first].trimmed.location)
            add(first, i, .paragraph(Span(range: range, text: (text as NSString).substring(with: range))))
            i += 1
        }
        self.blocks = blocks
    }

    /// The text in one or two short lines, without marks: for lists of past readings.
    static func plain(_ text: String) -> String {
        let parts: [String] = Markup(text).blocks.compactMap { block in
            switch block.kind {
            case .paragraph(let span), .heading(_, let span), .quote(let span): return Inline(span).string
            case .list(let items): return items.map { Inline($0.content).string }.joined(separator: " · ")
            case .table(let header, let rows):
                return (header ?? rows.first).map { $0.cells.map { Inline($0).string }.joined(separator: " · ") }
            case .code, .rule: return nil
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Lines

    struct Line {
        let range: NSRange
        let text: String

        var isBlank: Bool { text.allSatisfy(\.isWhitespace) }

        /// The range without leading and trailing whitespace.
        var trimmed: NSRange {
            let ns = text as NSString
            var start = 0, end = ns.length
            while start < end, Self.space(ns.character(at: start)) { start += 1 }
            while end > start, Self.space(ns.character(at: end - 1)) { end -= 1 }
            return NSRange(location: range.location + start, length: end - start)
        }

        func match(_ regex: NSRegularExpression) -> NSTextCheckingResult? {
            regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        }

        func matches(_ regex: NSRegularExpression) -> Bool { match(regex) != nil }

        func span(_ local: NSRange) -> Span {
            Span(range: NSRange(location: range.location + local.location, length: local.length),
                 text: (text as NSString).substring(with: local))
        }

        private static func space(_ c: unichar) -> Bool { c == 32 || c == 9 }
    }

    private static func lines(of text: NSString, from start: Int) -> [Line] {
        var lines: [Line] = []
        var location = min(max(start, 0), text.length)
        while location < text.length {
            var end = 0, contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            lines.append(Line(range: range, text: text.substring(with: range)))
            location = end
        }
        return lines
    }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static let fence = regex(#"^\s*(```|~~~)"#)
    private static let heading = regex(#"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#)
    private static let rule = regex(#"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#)
    private static let listItem = regex(#"^(\s*)([-*+•]|\d{1,3}[.)])\s+(\S.*)$"#)
    private static let quote = regex(#"^\s*>\s?(.*)$"#)
    private static let separator = regex(#"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$"#)
    /// A row as most write it: starting with a pipe, with at least one more.
    private static let pipeRow = regex(#"^\s*\|.*\|"#)

    private static func startsBlock(_ lines: [Line], at i: Int) -> Bool {
        let line = lines[i]
        return line.matches(fence) || line.matches(heading) || line.match(listItem) != nil
            || line.match(quote) != nil || startsTable(lines, at: i)
    }

    // MARK: Tables

    private static func startsTable(_ lines: [Line], at i: Int) -> Bool {
        if lines[i].matches(pipeRow) { return true }
        // Without the outer pipes: "a | b" followed by its rule row.
        return lines[i].text.contains("|") && i + 1 < lines.count && lines[i + 1].matches(separator)
    }

    private static func table(_ lines: [Line], from start: Int) -> (header: Row?, rows: [Row], last: Int) {
        var rows: [Row] = []
        var headerRows: Int?
        var last = start
        var i = start
        while i < lines.count {
            let line = lines[i]
            if line.matches(separator), !rows.isEmpty, headerRows == nil {
                headerRows = rows.count
            } else if !line.isBlank, line.text.contains("|") {
                rows.append(row(line))
            } else if line.isBlank, i + 1 < lines.count, lines[i + 1].matches(pipeRow),
                      !(i + 2 < lines.count && lines[i + 2].matches(separator)) {
                // A blank line inside a table (where an older entry lost its rule row): it goes on.
            } else {
                break
            }
            last = i
            i += 1
        }
        if headerRows == nil, rows.count >= 2, !rows[0].cells.contains(where: { $0.text.contains(where: \.isNumber) }) {
            // No rule row: a first row without numbers is taken for the header.
            headerRows = 1
        }
        guard let headerRows, headerRows > 0, rows.count > headerRows else { return (nil, rows, last) }
        return (rows[0], Array(rows.dropFirst(headerRows)), last)
    }

    /// Splits a row at its pipes (not at escaped ones); the outer pipes have no cell.
    private static func row(_ line: Line) -> Row {
        let ns = line.text as NSString
        var bounds: [Int] = []
        for k in 0..<ns.length where ns.character(at: k) == 124 && (k == 0 || ns.character(at: k - 1) != 92) {
            bounds.append(k)
        }
        var segments: [NSRange] = []
        var from = 0
        for bound in bounds {
            segments.append(NSRange(location: from, length: bound - from))
            from = bound + 1
        }
        segments.append(NSRange(location: from, length: ns.length - from))
        let blank = { (r: NSRange) in ns.substring(with: r).allSatisfy(\.isWhitespace) }
        if let first = segments.first, blank(first), line.text.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            segments.removeFirst()
        }
        if let last = segments.last, blank(last), line.text.trimmingCharacters(in: .whitespaces).hasSuffix("|") {
            segments.removeLast()
        }
        let cells = segments.map { segment -> Span in
            var start = segment.location, end = NSMaxRange(segment)
            while start < end, ns.character(at: start) == 32 || ns.character(at: start) == 9 { start += 1 }
            while end > start, ns.character(at: end - 1) == 32 || ns.character(at: end - 1) == 9 { end -= 1 }
            return line.span(NSRange(location: start, length: end - start))
        }
        return Row(range: line.trimmed, cells: cells)
    }

    // MARK: Lists

    private static func list(_ lines: [Line], from start: Int, in text: NSString) -> (items: [Item], last: Int) {
        var items: [(first: Int, last: Int, depth: Int, number: String?, content: Int)] = []
        var last = start
        var i = start
        while i < lines.count {
            let line = lines[i]
            if let match = line.match(listItem) {
                let indent = (line.text as NSString).substring(with: match.range(at: 1))
                let depth = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2
                let marker = (line.text as NSString).substring(with: match.range(at: 2))
                items.append((i, i, min(depth, 4), marker.first?.isNumber == true ? marker : nil,
                              line.range.location + match.range(at: 3).location))
            } else if line.isBlank {
                // A blank line between items keeps the list going.
                guard i + 1 < lines.count, lines[i + 1].match(listItem) != nil else { break }
                i += 1
                continue
            } else if !items.isEmpty, !startsBlock(lines, at: i) {
                // A wrapped line of the item before.
                items[items.count - 1].last = i
            } else {
                break
            }
            last = i
            i += 1
        }
        let result = items.map { item -> Item in
            let end = NSMaxRange(lines[item.last].range)
            let content = NSRange(location: item.content, length: end - item.content)
            let whole = NSRange(location: lines[item.first].trimmed.location, length: end - lines[item.first].trimmed.location)
            return Item(range: whole, depth: item.depth, number: item.number,
                        content: Span(range: content, text: text.substring(with: content)))
        }
        return (result, last)
    }
}

/// Inline Markdown (bold, italics, code, links) made into styled text, keeping track of
/// where each shown character came from, so a range of the source can be marked in it.
struct Inline {
    enum Style { case plain, bold, italic, code, strike, link }

    struct Run {
        let source: NSRange
        let text: String
        let style: Style
    }

    let runs: [Run]
    var string: String { runs.map(\.text).joined() }

    private static let pattern = try! NSRegularExpression(pattern: [
        #"!\[[^\]]*\]\([^)]*\)"#,                                   // 1 image: dropped (no group)
        #"`([^`]+)`"#,                                               // 1 code
        #"\*\*(.+?)\*\*|__(.+?)__"#,                                 // 2, 3 bold
        #"(?<![\*\w])\*(?![\s*])(.+?)(?<!\s)\*(?!\*)|(?<!\w)_(?![\s_])(.+?)(?<!\s)_(?!\w)"#,  // 4, 5 italic
        #"~~(.+?)~~"#,                                               // 6 strike
        #"\[([^\]]+)\]\([^)]*\)"#,                                   // 7 link: its text
        #"(?<=\p{L})-[ \t]*\r?\n[ \t]*(?=\p{Ll})"#,                    // a word split over two lines: joined
        #"[ \t]*\r?\n[ \t]*(?:>[ \t]?)?"#,                              // a line break: a space
    ].joined(separator: "|"))

    init(_ span: Markup.Span) {
        let ns = span.text as NSString
        var runs: [Run] = []
        var at = 0
        func plain(upTo end: Int) {
            guard end > at else { return }
            let local = NSRange(location: at, length: end - at)
            runs.append(Run(source: NSRange(location: span.range.location + at, length: local.length),
                            text: ns.substring(with: local), style: .plain))
        }
        for match in Self.pattern.matches(in: span.text, range: NSRange(location: 0, length: ns.length)) {
            plain(upTo: match.range.location)
            let styles: [Style] = [.code, .bold, .bold, .italic, .italic, .strike, .link]
            if let k = (1...7).first(where: { match.range(at: $0).location != NSNotFound }) {
                let inner = match.range(at: k)
                runs.append(Run(source: NSRange(location: span.range.location + inner.location, length: inner.length),
                                text: ns.substring(with: inner), style: styles[k - 1]))
            } else if ns.substring(with: match.range).hasPrefix("-") {
                runs.append(Run(source: match.range.offset(by: span.range.location), text: "", style: .plain))
            } else if ns.substring(with: match.range).contains("\n") {
                runs.append(Run(source: NSRange(location: span.range.location + match.range.location, length: match.range.length),
                                text: " ", style: .plain))
            }
            at = NSMaxRange(match.range)
        }
        plain(upTo: ns.length)
        self.runs = runs
    }

    /// Where a position of the source ends up in the shown text.
    func position(of location: Int) -> Int {
        var shown = 0
        for run in runs {
            let length = (run.text as NSString).length
            if location < run.source.location { return shown }
            if location < NSMaxRange(run.source) {
                return shown + (length == run.source.length ? location - run.source.location : 0)
            }
            shown += length
        }
        return shown
    }

    /// A range of the source in the shown text, nil when nothing of it is shown.
    func shown(_ range: NSRange) -> NSRange? {
        let start = position(of: range.location), end = position(of: NSMaxRange(range))
        return end > start ? NSRange(location: start, length: end - start) : nil
    }
}

private extension NSRange {
    func offset(by delta: Int) -> NSRange { NSRange(location: location + delta, length: length) }
}
