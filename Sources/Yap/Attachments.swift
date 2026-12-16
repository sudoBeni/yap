import AppKit
import SwiftUI

/// What a reply holds besides what is said, so you need not go to the chat for it:
/// the files it names (click opens them), the texts it wrote out for you (a quoted
/// message, a code block: they fold out and copy), its tables, and the whole reply.
struct Attachment: Identifiable, Equatable {
    enum Kind: Equatable {
        case file(path: String)
        /// Written out to be used: a quoted draft, a code block.
        case text(String, code: Bool)
        /// A table's Markdown.
        case table(String)
    }

    let kind: Kind
    let title: String
    var id: String { title + "\(kind)".prefix(80) }

    /// Finds them in a reply's text (without its Yap block). Paths may be absolute, from
    /// home, or relative to where the session runs; only ones that exist count.
    static func find(in body: String, cwd: String) -> [Attachment] {
        var found: [Attachment] = []
        let ns = body as NSString
        let blocks = Markup(body).blocks
        var tables = 0
        for (index, block) in blocks.enumerated() {
            let source = ns.substring(with: block.range)
            switch block.kind {
            case .quote:
                let text = source.components(separatedBy: "\n")
                    .map { $0.replacingOccurrences(of: #"^\s*>\s?"#, with: "", options: .regularExpression) }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                // A line or two quoted is a remark; a draft is longer.
                guard text.count >= 160 || text.components(separatedBy: "\n").count >= 3 else { continue }
                found.append(Attachment(kind: .text(plain(text), code: false), title: title(before: index, in: blocks, body: ns) ?? "Text"))
            case .code(let code):
                let lines = code.components(separatedBy: "\n").count
                guard lines >= 3 else { continue }
                found.append(Attachment(kind: .text(code, code: true), title: title(before: index, in: blocks, body: ns) ?? "Code"))
            case .table:
                tables += 1
                found.append(Attachment(kind: .table(source), title: title(before: index, in: blocks, body: ns) ?? "Tabelle \(tables)"))
            default: break
            }
        }
        var seen = Set<String>()
        for path in paths(in: body, cwd: cwd) where seen.insert(path).inserted {
            found.append(Attachment(kind: .file(path: path), title: (path as NSString).lastPathComponent))
        }
        return found
    }

    /// What a reading shows under its text: a session's reply, all of it; a bot's (whose whole
    /// reply is read and shown anyway), only the files it names.
    static func of(body: String?, spoken: String, bot: Bool, cwd: String) -> [Attachment] {
        if bot { return find(in: spoken, cwd: cwd).filter { if case .file = $0.kind { true } else { false } } }
        guard let body, !body.isEmpty else { return [] }
        return find(in: body, cwd: cwd)
    }

    /// A heading just above, or a short lead-in line ending in ":" ("Die Nachricht:").
    private static func title(before index: Int, in blocks: [Markup.Block], body: NSString) -> String? {
        for block in blocks[max(0, index - 2)..<index].reversed() {
            switch block.kind {
            case .heading(_, let span):
                return Inline(span).string.trimmingCharacters(in: .whitespaces)
            case .paragraph(let span):
                let line = Inline(span).string.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasSuffix(":"), line.count <= 70 { return String(line.dropLast()) }
                return nil
            default: return nil
            }
        }
        return nil
    }

    /// Markdown emphasis off, for pasting into a mail.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
    }

    private static let pathPattern = try! NSRegularExpression(
        pattern: #"`([~/]?[^`\n]*?/[^`\n]+|[^`\s/]+\.[A-Za-z0-9]{1,5})`|\]\(([^)\s]+)\)|(?<![\w/.])((?:~|/Users|/Applications|/Volumes|/private|/tmp)/[^\s`'"<>()\]]+)"#)

    /// Paths that exist, in the order they come; files and folders, no more than ten.
    private static func paths(in body: String, cwd: String) -> [String] {
        var result: [String] = []
        let ns = body as NSString
        for match in pathPattern.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            let raw = (1...3).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map(ns.substring)
            guard var raw = raw?.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:")) else { continue }
            if raw.hasPrefix("http") || raw.contains("://") && !raw.hasPrefix("file://") { continue }
            if raw.hasPrefix("file://") { raw = String(raw.dropFirst(7)) }
            raw = raw.removingPercentEncoding ?? raw
            // "file.swift:42" points at a line: the file is what to open.
            raw = raw.replacingOccurrences(of: #":\d+(:\d+)?$"#, with: "", options: .regularExpression)
            var path = (raw as NSString).expandingTildeInPath
            if !path.hasPrefix("/") {
                guard !cwd.isEmpty else { continue }
                path = (cwd as NSString).appendingPathComponent(path)
            }
            path = (path as NSString).standardizingPath
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), path != cwd, path != NSHomeDirectory(),
                  // A folder near the root ("/Users", "/Applications/X.app") is no attachment.
                  !folder.boolValue || (path as NSString).pathComponents.count > 4 else { continue }
            result.append(path)
            if result.count == 10 { break }
        }
        return result
    }
}

/// Under the text being read: what the reply holds, as chips. A text or table folds out
/// below them with a copy button; a file opens; "Ganze Antwort" shows the reply as written.
struct AttachmentsBar: View {
    let attachments: [Attachment]
    /// The whole reply (without the Yap block), when it says more than was spoken.
    let body_: String?
    @State private var open: String?
    private static let whole = "whole"

    init(attachments: [Attachment], body: String?, open: String? = nil) {
        self.attachments = attachments
        self.body_ = body
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6) {
                ForEach(attachments) { item in chip(item) }
                if body_ != nil {
                    Chip(symbol: "text.alignleft", title: "Ganze Antwort", on: open == Self.whole) { toggle(Self.whole) }
                        .help("Die Antwort, wie sie im Chat steht")
                }
            }
            if let open, let detail = detail(open) {
                detail.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: open)
    }

    @ViewBuilder private func chip(_ item: Attachment) -> some View {
        switch item.kind {
        case .file(let path):
            Chip(symbol: symbol(for: path), title: item.title, on: false) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                .help(path.replacingOccurrences(of: NSHomeDirectory(), with: "~") + "\nKlick öffnet · Rechtsklick für mehr")
                .contextMenu {
                    Button("Öffnen") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                    Button("Pfad kopieren") { copy(path) }
                }
        case .text(_, let code):
            Chip(symbol: code ? "chevron.left.forwardslash.chevron.right" : "text.quote", title: item.title,
                 on: open == item.id) { toggle(item.id) }
        case .table:
            Chip(symbol: "tablecells", title: item.title, on: open == item.id) { toggle(item.id) }
        }
    }

    private func detail(_ id: String) -> AnyView? {
        if id == Self.whole, let body_ {
            return AnyView(card(copyText: body_) {
                MarkupView(markup: Markup(body_))
            })
        }
        guard let item = attachments.first(where: { $0.id == id }) else { return nil }
        switch item.kind {
        case .text(let text, let code):
            return AnyView(card(copyText: text) {
                Text(text)
                    .font(code ? .system(size: 12, design: .monospaced) : .system(size: 13))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            })
        case .table(let markdown):
            return AnyView(card(copyText: markdown) { MarkupView(markup: Markup(markdown)) })
        case .file:
            return nil
        }
    }

    private func card<Content: View>(copyText: String, @ViewBuilder content: () -> Content) -> some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.vertical) {
                content().padding(12).padding(.trailing, 28)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            CopyButton(text: copyText).padding(6)
        }
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func toggle(_ id: String) { open = open == id ? nil : id }

    private func symbol(for path: String) -> String {
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue { return "folder" }
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg": return "photo"
        case "pdf": return "doc.richtext"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "m4a", "wav", "flac": return "waveform"
        case "md", "txt", "rtf": return "doc.text"
        case "html": return "globe"
        case "csv", "xlsx", "numbers": return "tablecells"
        case "pptx", "key": return "rectangle.on.rectangle"
        default: return "doc"
        }
    }
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct Chip: View {
    let symbol: String
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Hover { hovering in
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(on ? Color.accent : .white.opacity(0.6))
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        .foregroundStyle(.white.opacity(on || hovering ? 0.95 : 0.75))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .frame(maxWidth: 220)
                .fixedSize()
                .background(on ? Color.accent.opacity(0.15) : hovering ? Color.surfaceHover : Color.surface, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(copied ? Color.accent : .white.opacity(0.6))
                .frame(width: 24, height: 24)
                .background(Color.black.opacity(0.35), in: Circle())
        }
        .buttonStyle(.plain)
        .help(copied ? "Kopiert" : "Kopieren")
    }
}

/// Chips in rows, wrapping to the next when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
