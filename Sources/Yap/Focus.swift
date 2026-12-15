import AppKit
import SwiftUI

/// Focus mode (from Yappy): one word at a time, its recognition letter always
/// at the same spot, so the eyes don't have to move (RSVP, as in Spritz). The
/// rest of the passage stays visible, greyed out, and slides past underneath.
struct FocusWordView: View {
    let text: String
    let word: NSRange?
    let sentence: NSRange?
    /// How wide the view is; the recognition letter sits a bit left of its middle.
    var width: CGFloat = 452
    var maxSize: CGFloat = 38
    /// Small, without the guide lines (under the folded notch).
    var compact = false

    private var anchor: CGFloat { (width * 0.39).rounded() }

    var body: some View {
        // One line: newlines become spaces (same length, so ranges still fit).
        let line = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ") as NSString
        let word = Self.withPunctuation(self.word, in: line) ?? NSRange(location: 0, length: 0)
        let characters = Array(line.substring(with: word))
        let pivot = Self.pivotIndex(characters.count)
        let leftLength = (String(characters.prefix(pivot)) as NSString).length
        let centerLength = characters.indices.contains(pivot) ? (String(characters[pivot]) as NSString).length : 0
        let pivotRange = NSRange(location: word.location + leftLength, length: centerLength)

        // Where the recognition letter sits in the whole line, and how wide the word is
        // around it; long words (German compounds) shrink everything to fit.
        let font = NSFont.systemFont(ofSize: maxSize, weight: .medium)
        let x = { (index: Int) in Self.offset(of: index, in: line, font) }
        let pivotX = (x(pivotRange.location) + x(NSMaxRange(pivotRange))) / 2
        let scale = min(1, (anchor - 8) / max(pivotX - x(word.location), 1),
                        (width - anchor - 8) / max(x(NSMaxRange(word)) - pivotX, 1))
        let sentence = self.sentence.flatMap { NSMaxRange($0) <= line.length ? $0 : nil }

        // The text itself never changes, it only slides; changing its colours would
        // make SwiftUI morph the glyphs. The highlights are masks that jump instantly.
        VStack(spacing: 6) {
            if !compact { guide }
            ZStack(alignment: .leading) {
                layer(line, .white.opacity(0.18))
                if let sentence {
                    layer(line, .white.opacity(0.45)).mask(alignment: .leading) { window(x(sentence.location), x(NSMaxRange(sentence))) }
                }
                layer(line, .white).mask(alignment: .leading) { window(x(word.location), x(NSMaxRange(word))) }
                layer(line, .accent).mask(alignment: .leading) { window(x(pivotRange.location), x(NSMaxRange(pivotRange))) }
            }
            .fixedSize()
            .offset(x: anchor - pivotX)
            .frame(width: width, height: maxSize * 1.3, alignment: .leading)
            .scaleEffect(scale, anchor: UnitPoint(x: anchor / width, y: 0.5))
            .transaction(value: word.location) { $0.animation = .easeInOut(duration: 0.18) }
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .black, location: 0.16),
                                         .init(color: .black, location: 0.84),
                                         .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            if !compact { guide }
        }
        .frame(width: width)
        .padding(.vertical, compact ? 0 : 4)
    }

    private func layer(_ line: NSString, _ color: Color) -> some View {
        Text(line as String)
            .font(.system(size: maxSize, weight: .medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }

    private func window(_ start: CGFloat, _ end: CGFloat) -> some View {
        Rectangle()
            .frame(width: max(end - start, 0))
            .offset(x: start)
            .transaction { $0.animation = nil }
    }

    /// A line with a notch above and below the recognition letter.
    private var guide: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            Rectangle().fill(Color.white.opacity(0.45)).frame(width: 2, height: 9).offset(x: anchor - 1)
        }
        .frame(width: width, height: 9)
    }

    /// The word being spoken, with punctuation that sticks to it ("Gehirn.").
    private static func withPunctuation(_ range: NSRange?, in text: NSString) -> NSRange? {
        guard let range, NSMaxRange(range) <= text.length else { return nil }
        var end = NSMaxRange(range)
        while end < text.length, let scalar = Unicode.Scalar(text.character(at: end)),
              CharacterSet.punctuationCharacters.contains(scalar) {
            end += 1
        }
        return NSRange(location: range.location, length: end - range.location)
    }

    /// Distance from the start of the line to the character at `index`. A bar is
    /// appended so trailing spaces count.
    private static func offset(of index: Int, in line: NSString, _ font: NSFont) -> CGFloat {
        guard index > 0 else { return 0 }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        return (line.substring(to: index) + "|" as NSString).size(withAttributes: attributes).width
            - ("|" as NSString).size(withAttributes: attributes).width
    }

    /// Optimal recognition point: slightly left of the middle of the word.
    static func pivotIndex(_ length: Int) -> Int {
        switch length {
        case ...1: 0
        case 2...5: 1
        case 6...9: 2
        case 10...13: 3
        default: 4
        }
    }
}

/// The text being read, in focus mode word by word, else nothing (the caller shows the paragraph).
struct FocusReading: View {
    var width: CGFloat
    var maxSize: CGFloat = 38
    var compact = false
    @ObservedObject private var reader = Reader.shared

    var body: some View {
        FocusWordView(text: reader.chunkText, word: reader.wordRange, sentence: reader.sentenceRange,
                      width: width, maxSize: maxSize, compact: compact)
    }
}

/// 👁 Fokus: switches between the paragraph and one word at a time (⌥⇧F).
struct FocusToggle: View {
    /// Only the eye, for beside the notch.
    var compact = false
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        Button { settings.focusMode.toggle() } label: {
            Group {
                if compact { Image(systemName: "eye").frame(width: 14, height: 16) } else { Label("Fokus", systemImage: "eye") }
            }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, compact ? 5 : 9)
                .padding(.vertical, 4)
                .foregroundStyle(settings.focusMode ? Color.accent : .white.opacity(0.6))
                .background(settings.focusMode ? Color.accent.opacity(0.16) : Color.surface, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(settings.focusMode ? "Wieder den Absatz zeigen (⌥⇧F)" : "Fokus: ein Wort nach dem anderen, immer an derselben Stelle (⌥⇧F)")
    }
}
