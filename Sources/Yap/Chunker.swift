import Foundation
import NaturalLanguage

/// A sentence: where it sits in the captured text (for the on-screen highlight)
/// and where its cleaned-up version sits in the chunk text that gets spoken.
struct Sentence {
    let source: NSRange
    let spoken: NSRange
}

/// A piece of text that is synthesized in one request.
struct Chunk {
    let text: String
    let sentences: [Sentence]
    let language: String?

    func sentenceIndex(at offset: Int) -> Int {
        sentences.lastIndex { $0.spoken.location <= offset } ?? 0
    }
}

enum Chunker {
    /// Splits text into sentence groups. The first chunk is kept short so audio
    /// starts quickly; the rest are synthesized ahead while earlier ones play.
    static func chunks(from text: String, firstLimit: Int = 160, limit: Int = 420) -> [Chunk] {
        let source = text as NSString
        let pieces = Spoken.pieces(of: text, limit: limit)

        var chunks: [Chunk] = []
        var group: [(range: NSRange, spoken: String)] = []
        var length = 0

        func flush() {
            guard !group.isEmpty else { return }
            var text = ""
            var sentences: [Sentence] = []
            for piece in group {
                if !text.isEmpty { text += " " }
                let start = (text as NSString).length
                text += piece.spoken
                sentences.append(Sentence(source: piece.range,
                                          spoken: NSRange(location: start, length: (piece.spoken as NSString).length)))
            }
            let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
            chunks.append(Chunk(text: text, sentences: sentences, language: language))
            group = []
            length = 0
        }

        var groupLanguage: String?
        for piece in pieces {
            let max = chunks.isEmpty ? firstLimit : limit
            // Start a new chunk at paragraph breaks and when the language
            // changes, so each chunk gets one fitting voice.
            let language = piece.spoken.count >= 20
                ? NLLanguageRecognizer.dominantLanguage(for: piece.spoken)?.rawValue : nil
            if let last = group.last {
                // Pieces of one table row share its range: no gap between them.
                let end = NSMaxRange(last.range)
                let paragraph = piece.range.location > end
                    && source.substring(with: NSRange(location: end, length: piece.range.location - end)).contains("\n\n")
                let switched = language != nil && groupLanguage != nil && language != groupLanguage
                if length + piece.spoken.count > max || paragraph || switched { flush() }
            }
            if group.isEmpty { groupLanguage = nil }
            groupLanguage = groupLanguage ?? language
            group.append(piece)
            length += piece.spoken.count + 1
        }
        flush()
        return chunks
    }

    /// Cleans text for speaking: joins words hyphenated across lines, drops
    /// citations, page references and footnote marks, replaces URLs, spells
    /// out common abbreviations and collapses whitespace.
    static func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\u{00AD}", with: "")
        text = cleanTerminal(text)
        text = replace(text, #"(\p{L})-[ \t]*\r?\n[ \t]*(\p{Ll})"#, "$1$2")
        // 10'910.00: the apostrophe only groups the thousands.
        text = replace(text, #"(?<=\d)['’](?=\d{3}\b)"#, "")
        text = replace(text, #"(?:https?://|www\.)[^\s)\]>]*[^\s)\]>.,;:!?]"#, "Link")
        text = replace(text, #"\b(?:doi:\s*)?10\.\d{4,}/[^\s)\]>]*[^\s)\]>.,;:!?]"#, "DOI")
        text = cleanAcademic(text)
        text = expandAbbreviations(text)
        return collapse(text)
    }

    /// Drops what readers skip in papers: numeric citations like [12] or
    /// [3–5], author-year citations like (Müller et al., 2019; Smith 2020),
    /// page references like (S. 12) or (pp. 3–4), and footnote superscripts
    /// after punctuation.
    static func cleanAcademic(_ raw: String) -> String {
        var text = raw
        text = replace(text, #"\s*\[\d+(?:\s*[,;–-]\s*\d+)*\]"#, "")
        text = replace(text, #"\s*\[[^\[\]]{0,80}\b(?:19|20)\d{2}[a-z]?\b[^\[\]]{0,20}\]"#, "")
        let year = #"(?:19|20)\d{2}[a-z]?"#
        let citation = #"(?:vgl\.|siehe|see|cf\.|e\.g\.|z\. ?B\.)?\s*(?:[^()]*?(?:et al\.?|\p{Lu}[\p{L}'’-]+)[^()]*?)?\s*"#
            + year + #"(?:\s*[,:]?\s*(?:S|pp?)\.?\s*\d+(?:\s*[-–]\s*\d+)?)?"#
        text = replace(text, #"\s*\((?:"# + citation + #")(?:\s*;\s*(?:"# + citation + #"))*\s*\)"#, "")
        text = replace(text, #"\s*\(\s*(?:S|pp?)\.?\s*\d+(?:\s*[-–]\s*\d+)?\s*\)"#, "")
        // Only after punctuation: after a letter or digit it is an exponent (x², km²).
        text = replace(text, #"(?<=[.,;:!?])[\x{00B9}\x{00B2}\x{00B3}\x{2070}-\x{2079}]+"#, "")
        return text
    }

    private static let abbreviations: [(String, String)] = [
        // German
        (#"z\. ?B\."#, "zum Beispiel"), (#"u\. ?a\."#, "unter anderem"), (#"d\. ?h\."#, "das heisst"),
        (#"bzw\."#, "beziehungsweise"), (#"vgl\."#, "vergleiche"), (#"usw\."#, "und so weiter"),
        (#"ggf\."#, "gegebenenfalls"), (#"i\. ?d\. ?R\."#, "in der Regel"), (#"evtl\."#, "eventuell"),
        (#"inkl\."#, "inklusive"), (#"zzgl\."#, "zuzüglich"), (#"sog\."#, "sogenannte"),
        (#"Abb\.(?=\s*\d)"#, "Abbildung"), (#"Tab\.(?=\s*\d)"#, "Tabelle"), (#"Kap\.(?=\s*\d)"#, "Kapitel"),
        (#"Abs\.(?=\s*\d)"#, "Absatz"), (#"Gl\.(?=\s*\d)"#, "Gleichung"), (#"Nr\.(?=\s*\d)"#, "Nummer"),
        (#"\bS\.(?=\s*\d)"#, "Seite"), (#"Jh\."#, "Jahrhundert"), (#"Mio\."#, "Millionen"), (#"Mrd\."#, "Milliarden"),
        // English
        (#"e\. ?g\."#, "for example"), (#"i\. ?e\."#, "that is"), (#"Fig\.(?=\s*\d)"#, "Figure"),
        (#"Eq\.(?=\s*\d)"#, "Equation"), (#"Sec\.(?=\s*\d)"#, "Section"), (#"Ch\.(?=\s*\d)"#, "Chapter"),
        (#"\bpp?\.(?=\s*\d)"#, "page"), (#"approx\."#, "approximately"), (#"w\. ?r\. ?t\."#, "with respect to"),
        // Both
        (#"\bca\."#, "circa"), (#"\bvs\."#, "versus"), (#"\betc\."#, "et cetera"), (#"\bresp\."#, "respectively"),
    ]

    /// Case-insensitive, so "Vgl." at a sentence start is covered too.
    private static let abbreviationExpressions: [(NSRegularExpression, String)] = abbreviations.compactMap {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}])"# + $0.0, options: .caseInsensitive) else { return nil }
        return (regex, $0.1)
    }

    /// Spells out abbreviations voices tend to stumble over ("z. B.", "Fig.").
    static func expandAbbreviations(_ raw: String) -> String {
        var text = raw
        for (regex, replacement) in abbreviationExpressions {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                                  withTemplate: replacement)
        }
        return text
    }

    /// Removes what terminals and Markdown add around the actual words:
    /// box drawing, prompt and bullet glyphs, Markdown emphasis and code marks.
    static func cleanTerminal(_ raw: String) -> String {
        var text = raw
        // Tables are read row by row before this (see `Speech`); a stray pipe is a pause.
        text = replace(text, #"\s*\|\s*"#, ", ")
        // Images go, links keep their words.
        text = replace(text, #"!\[[^\]]*\]\([^)]*\)"#, "")
        text = replace(text, #"\[([^\]]+)\]\([^)]*\)"#, "$1")
        // Lines that stand alone (commands, headings, bold labels) get a pause.
        text = replace(text, #"(?m)^\s*[$%❯➜>]\s+(.+)$"#, "$1.")
        text = replace(text, #"(?m)^\s*#{1,6}\s+(.+)$"#, "$1.")
        text = replace(text, #"(?m)^\s*\*\*(.+?)\*\*:?\s*$"#, "$1.")
        // Box drawing, block elements, braille spinners, prompt and bullet glyphs.
        // › and » only at a line's start: elsewhere they close a quote («so»).
        text = replace(text, #"(?m)^\s*[›»]\s+"#, "")
        text = replace(text, #"[\x{2500}-\x{259F}\x{2800}-\x{28FF}⏺⎿●○◦▪▸►▶❯➜✻✳✶✢·]+"#, " ")
        // Markdown emphasis, inline code and list bullets.
        text = replace(text, #"(\*\*|__|~~|`{1,3})"#, "")
        text = replace(text, #"(?m)^\s*[-*+•]\s+"#, "")
        text = replace(text, #"([.!?:;,])\."#, "$1")
        return text
    }

    static func collapse(_ text: String) -> String {
        replace(text, #"\s+"#, " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private

    private static let singleLineBreak = try! NSRegularExpression(pattern: "(?<!\n)\n(?!\n)")

    /// Sentence ranges in a part of the original text. Single line breaks (PDFs, OCR) are
    /// treated as spaces so wrapped sentences stay whole; the replacements keep
    /// the length, so the ranges stay valid for the original text.
    static func sentenceRanges(in source: NSString, within block: NSRange) -> [NSRange] {
        let flat = source.substring(with: block).replacingOccurrences(of: "\r", with: " ")
        let normalized = singleLineBreak.stringByReplacingMatches(
            in: flat, range: NSRange(location: 0, length: (flat as NSString).length), withTemplate: " ")

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = normalized
        var ranges: [NSRange] = []
        tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
            let local = NSRange(range, in: normalized)
            let trimmed = trim(NSRange(location: block.location + local.location, length: local.length), in: source)
            if trimmed.length > 0 { ranges.append(trimmed) }
            return true
        }
        return ranges
    }

    /// Breaks overly long sentences (lists, run-ons) at a comma or space.
    static func split(_ range: NSRange, in source: NSString, limit: Int) -> [NSRange] {
        guard range.length > limit else { return [range] }
        let window = NSRange(location: range.location, length: limit)
        var cut = range.location + limit
        for separator in [". ", ", ", "; ", ": ", " – ", " "] {
            let found = source.range(of: separator, options: .backwards, range: window)
            if found.location != NSNotFound && found.location > range.location + limit / 3 {
                cut = found.location + found.length
                break
            }
        }
        let head = trim(NSRange(location: range.location, length: cut - range.location), in: source)
        let tail = trim(NSRange(location: cut, length: NSMaxRange(range) - cut), in: source)
        return [head] + (tail.length > 0 ? split(tail, in: source, limit: limit) : [])
    }

    private static func trim(_ range: NSRange, in source: NSString) -> NSRange {
        var start = range.location
        var end = NSMaxRange(range)
        while start < end, isSpace(source.character(at: start)) { start += 1 }
        while end > start, isSpace(source.character(at: end - 1)) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func isSpace(_ c: unichar) -> Bool {
        Unicode.Scalar(c).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
}
