import AppKit
import SwiftUI

/// Something a summary shows while one of its say: lines is spoken: a picture
/// (a file or a link) or a table from the reply. The session asks for it with a
/// `show:` line right before that say: line, and refers to it in what it says.
struct Visual: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case image, table }

    var kind: Kind
    /// The picture's path or URL, or the table's Markdown.
    var source: String
    var caption: String?
    /// Where in the summary's text the say: line it belongs to sits (UTF-16).
    var start: Int
    var length: Int

    var id: String { "\(start):\(kind.rawValue):\(source.hashValue)" }
    var range: NSRange { NSRange(location: start, length: length) }

    /// A show: line's target as the agent wrote it, resolved against the reply it came with:
    /// "table 2" (or "Tabelle 2", "table") is the reply's second table; anything else a picture's
    /// path (~ allowed) or http(s) URL. Nil when there is no such table or file.
    static func resolve(_ target: String, caption: String?, in reply: String, range: NSRange) -> Visual? {
        let target = target.trimmingCharacters(in: CharacterSet(charactersIn: " `\"'<>"))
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
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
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
            .frame(maxWidth: .infinity, maxHeight: 280)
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
