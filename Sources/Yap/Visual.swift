import AppKit
import SwiftUI

/// Something a summary shows while one of its say: lines is spoken: a picture
/// (a file or a link) or a table from the reply. The session asks for it with a
/// `show:` line right before that say: line, and refers to it in what it says.
struct Visual: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case image, table, diagram }

    var kind: Kind
    /// The picture's path or URL, or the table's Markdown.
    var source: String
    var caption: String?
    /// Where in the summary's text the say: line it belongs to sits (UTF-16).
    var start: Int
    var length: Int
    /// A diagram's part lit up now (from 1); nil shows it whole.
    var step: Int?
    /// The first part lit with `step`, when one line is about several.
    var from: Int?

    /// A diagram keeps its id through its steps, so only the light moves.
    var id: String { kind == .diagram ? "diagram:\(source.hashValue)" : "\(start):\(kind.rawValue):\(source.hashValue)" }
    var range: NSRange { NSRange(location: start, length: length) }

    /// A show: line's target as the agent wrote it, resolved against the reply it came with:
    /// "table 2" (or "Tabelle 2", "table") is the reply's second table; anything else a picture's
    /// path (~ allowed) or http(s) URL. Nil when there is no such table or file.
    static func resolve(_ target: String, caption: String?, in reply: String, range: NSRange) -> Visual? {
        let target = target.trimmingCharacters(in: CharacterSet(charactersIn: " `\"'<>"))
        // A small diagram Yap draws itself, or the next step of the one before (see `linked`).
        if Diagram.parse(target) != nil {
            return Visual(kind: .diagram, source: target, caption: caption, start: range.location, length: range.length)
        }
        if let match = target.range(of: #"^(step|schritt)\s*(\d+)$"#, options: [.regularExpression, .caseInsensitive]) {
            let number = Int(target[match].filter(\.isNumber)) ?? 1
            return Visual(kind: .diagram, source: "", caption: caption, start: range.location, length: range.length, step: number)
        }
        if let match = target.range(of: #"^(table|tabelle)\s*#?\s*(\d*)$"#, options: [.regularExpression, .caseInsensitive]) {
            let number = Int(target[match].filter(\.isNumber)) ?? 1
            let tables = Markup(reply).blocks.filter { if case .table = $0.kind { true } else { false } }
            guard tables.indices.contains(number - 1) else { return nil }
            let markdown = (reply as NSString).substring(with: tables[number - 1].range)
            return Visual(kind: .table, source: markdown, caption: caption, start: range.location, length: range.length)
        }
        if target.hasPrefix("http://") || target.hasPrefix("https://") {
            return Visual(kind: .image, source: target, caption: caption, start: range.location, length: range.length)
        }
        let path = (target as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        return Visual(kind: .image, source: path, caption: caption, start: range.location, length: range.length)
    }

    /// A diagram's steps take its source; a diagram stays up through the say: lines after it
    /// until something else is shown; with steps to come it starts on the first.
    static func linked(_ visuals: [Visual], textLength: Int) -> [Visual] {
        var out: [Visual] = []
        var diagram: Int?
        var last: Int?
        for var visual in visuals {
            if visual.kind == .diagram && visual.source.isEmpty {
                guard let index = diagram else { continue }
                let first = out[index]
                visual.source = first.source
                if visual.caption == nil { visual.caption = first.caption }
                let count = Diagram.parse(first.source)?.count ?? 1
                let step = min(max(visual.step ?? 1, 1), count)
                visual.step = step
                if let previous = last {
                    // Jumping ahead lights what lies between too; going back, just that part.
                    visual.from = step > previous ? previous + 1 : step
                } else {
                    // The diagram's own line covers everything before the first step.
                    out[index].step = max(step - 1, 1)
                    out[index].from = 1
                    visual.from = step > 1 ? step : 1
                }
                last = step
            } else if visual.kind == .diagram {
                diagram = out.count
                last = nil
            } else {
                diagram = nil
                last = nil
            }
            out.append(visual)
        }
        // A diagram runs on to the next thing shown, or the end.
        for index in out.indices where out[index].kind == .diagram {
            let end = index + 1 < out.count ? out[index + 1].start : textLength
            out[index].length = max(out[index].length, end - out[index].start)
        }
        return out
    }

    /// Moved along when something (the "Aus <project>." intro) goes in front of the text.
    func shifted(by offset: Int) -> Visual {
        var copy = self
        copy.start += offset
        return copy
    }
}

/// In the reading island, above the text: what is being talked about, big.
struct VisualStage: View {
    let visual: Visual
    var maxHeight: CGFloat = 270

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
            if let caption = visual.caption, !caption.isEmpty {
                Text(caption).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch visual.kind {
        case .table:
            ScrollView(.vertical) {
                MarkupView(markup: Markup(visual.source))
            }
            .scrollIndicators(.never)
            .frame(maxHeight: maxHeight - 10)
            .fixedSize(horizontal: false, vertical: true)
        case .diagram:
            if let diagram = Diagram.parse(visual.source) {
                DiagramView(diagram: diagram, step: visual.step, from: visual.from)
            }
        case .image:
            Group {
                if visual.source.hasPrefix("http") {
                    AsyncImage(url: URL(string: visual.source)) { phase in
                        if let image = phase.image {
                            picture(image)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.surface)
                                .frame(height: 120)
                                .overlay(ProgressView().controlSize(.small))
                        }
                    }
                } else if let image = NSImage(contentsOfFile: visual.source) {
                    picture(Image(nsImage: image))
                } else {
                    Text((visual.source as NSString).lastPathComponent)
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .onTapGesture { open() }
            .help("Öffnen")
        }
    }

    private func picture(_ image: Image) -> some View {
        image.resizable().interpolation(.high).scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: maxHeight)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func open() {
        if visual.source.hasPrefix("http") {
            if let url = URL(string: visual.source) { NSWorkspace.shared.open(url) }
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: visual.source))
        }
    }
}
