import Foundation
import NaturalLanguage

/// What the voice says for each block of a text, and which part of the text
/// each spoken piece belongs to (that part lights up while it is heard).
///
/// Paragraphs are read sentence by sentence; headings and list items each get
/// a pause; a table is read row by row, every value with its column's name,
/// and a long one is summed up instead; code isn't read.
enum Spoken {
    /// Up to this many rows, a table is read whole; a longer one is summed up with its first rows.
    static let wholeTable = 8
    static let firstRows = 3

    static func pieces(of text: String, limit: Int) -> [(range: NSRange, spoken: String)] {
        let source = text as NSString
        let english = NLLanguageRecognizer.dominantLanguage(for: text) == .english
        var pieces: [(range: NSRange, spoken: String)] = []

        func prose(_ range: NSRange, pause: Bool = false, number: String? = nil) {
            var added: [(range: NSRange, spoken: String)] = []
            for sentence in Chunker.sentenceRanges(in: source, within: range) {
                for part in Chunker.split(sentence, in: source, limit: limit) {
                    let spoken = Chunker.clean(source.substring(with: part))
                    if spoken.rangeOfCharacter(from: .alphanumerics) != nil { added.append((part, spoken)) }
                }
            }
            // "3." alone would be a sentence of its own: it goes with the item's first one.
            if let number, !added.isEmpty { added[0].spoken = number + " " + added[0].spoken }
            if pause, let last = added.last?.spoken, !last.hasSuffix(punctuation) {
                added[added.count - 1].spoken += "."
            }
            pieces += added
        }

        func say(_ range: NSRange, _ text: String) {
            for part in wrap(text, limit: limit) { pieces.append((range, part)) }
        }

        func table(_ header: Markup.Row?, _ rows: [Markup.Row]) {
            let names = header?.cells.map { Chunker.clean($0.text) } ?? []
            guard rows.count > wholeTable else {
                for row in rows { say(row.range, line(row, names: names)) }
                return
            }
            let about = names.filter { !$0.isEmpty }
            let intro = english
                ? "A table with \(rows.count) rows" + (about.isEmpty ? "" : " on " + joined(about, and: "and")) + ". The first \(firstRows):"
                : "Eine Tabelle mit \(rows.count) Zeilen" + (about.isEmpty ? "" : " zu " + joined(about, and: "und")) + ". Die ersten \(firstRows == 3 ? "drei" : String(firstRows)):"
            say(header?.range ?? rows[0].range, intro)
            for row in rows.prefix(firstRows) { say(row.range, line(row, names: names)) }
            let rest = NSRange(location: rows[firstRows].range.location,
                               length: NSMaxRange(rows[rows.count - 1].range) - rows[firstRows].range.location)
            say(rest, english ? "The rest is in the preview." : "Den Rest siehst du in der Vorschau.")
        }

        for block in Markup(text).blocks {
            switch block.kind {
            case .paragraph(let span), .quote(let span): prose(span.range)
            case .heading(_, let span): prose(span.range, pause: true)
            case .list(let items):
                for item in items { prose(item.content.range, pause: true, number: item.number) }
            case .table(let header, let rows): table(header, rows)
            case .code, .rule: break
            }
        }
        return pieces.filter { $0.spoken.rangeOfCharacter(from: .alphanumerics) != nil }
    }

    /// A row as a sentence: its first cell names it, the others follow with their column's name.
    /// "SVRI 2627020: Betrag 10910.00, Fällig 06.12."
    static func line(_ row: Markup.Row, names: [String]) -> String {
        let cells = row.cells.map { Chunker.clean($0.text) }
        guard let first = cells.first else { return "" }
        let rest = cells.indices.dropFirst().compactMap { k -> String? in
            guard !cells[k].isEmpty else { return nil }
            let name = k < names.count ? names[k] : ""
            return name.isEmpty || name == cells[k] ? cells[k] : name + " " + cells[k]
        }
        var sentence: String
        if names.isEmpty {
            sentence = ([first] + rest).filter { !$0.isEmpty }.joined(separator: ", ")
        } else if first.isEmpty {
            sentence = rest.joined(separator: ", ")
        } else {
            sentence = rest.isEmpty ? first : first + ": " + rest.joined(separator: ", ")
        }
        if !sentence.isEmpty, !sentence.hasSuffix(punctuation) { sentence += "." }
        return sentence
    }

    private static let punctuation = Set<Character>(".!?:;…")

    private static func joined(_ words: [String], and: String) -> String {
        words.count < 2 ? words.joined() : words.dropLast().joined(separator: ", ") + " \(and) " + words.last!
    }

    /// A long row in pieces the voice can take, cut after a comma.
    private static func wrap(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var parts: [String] = []
        var current = ""
        for piece in text.components(separatedBy: ", ") {
            let next = current.isEmpty ? piece : current + ", " + piece
            if next.count > limit, !current.isEmpty {
                parts.append(current + ",")
                current = piece
            } else {
                current = next
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}

private extension String {
    func hasSuffix(_ set: Set<Character>) -> Bool { last.map(set.contains) ?? false }
}
