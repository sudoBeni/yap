import AppKit
import NaturalLanguage

/// An Orca bot: a Claude session Orca runs on its own, in `~/.orca/bots/<folder>`.
/// Yap reads everything a bot says (it gets no Yap instructions, its replies are
/// meant for its chat), in the bot's own voice if you gave it one, and shows
/// the bot's avatar while it speaks.
struct Bot: Equatable, Identifiable {
    let name: String
    let folder: String
    /// As Orca stores it in bot.json: "mascot:P3", or a picture file.
    let avatar: String?

    var id: String { folder }

    static let home = (NSHomeDirectory() as NSString).appendingPathComponent(".orca/bots")

    /// The bot a session's folder belongs to, if it is one.
    static func at(_ path: String) -> Bot? {
        let prefix = home + "/"
        guard path.hasPrefix(prefix),
              let name = path.dropFirst(prefix.count).split(separator: "/").first.map(String.init) else { return nil }
        return load(prefix + name)
    }

    /// All bots on this Mac.
    static func all() -> [Bot] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        return names.sorted().compactMap { load(home + "/" + $0) }
    }

    private static func load(_ folder: String) -> Bot? {
        guard let data = FileManager.default.contents(atPath: folder + "/bot.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Bot(name: json["name"] as? String ?? (folder as NSString).lastPathComponent, folder: folder,
                   avatar: json["avatar"] as? String)
    }

    // MARK: Avatar

    private static let orcaAssets = "/Applications/Orca.app/Contents/Resources/app.asar.unpacked/out/renderer/assets"
    nonisolated(unsafe) private static var images: [String: NSImage] = [:]

    /// The bot's picture: Orca's mascot it picked, or its own picture file.
    var image: NSImage? {
        if let cached = Bot.images[folder] { return cached }
        guard let path = imagePath, let image = NSImage(contentsOfFile: path) else { return nil }
        Bot.images[folder] = image
        return image
    }

    private var imagePath: String? {
        let fm = FileManager.default
        if let avatar, avatar.hasPrefix("mascot:") {
            // Orca ships each mascot as "<code>-<hash>.webp", beside "-cut-" and "-rim-" variants.
            let code = String(avatar.dropFirst("mascot:".count))
            let files = (try? fm.contentsOfDirectory(atPath: Bot.orcaAssets)) ?? []
            let match = files.first {
                $0.hasPrefix(code + "-") && $0.hasSuffix(".webp")
                    && !$0.hasPrefix(code + "-cut-") && !$0.hasPrefix(code + "-rim-")
            }
            return match.map { Bot.orcaAssets + "/" + $0 }
        }
        if let avatar {
            let path = avatar.hasPrefix("/") ? avatar : folder + "/" + avatar
            if fm.fileExists(atPath: path) { return path }
        }
        for name in ["avatar.png", "avatar.jpg", "avatar.webp"] where fm.fileExists(atPath: folder + "/" + name) {
            return folder + "/" + name
        }
        return nil
    }

    // MARK: What to say

    /// A bot reply as Yap reads and keeps it: without the Yap block, inline visuals and images.
    /// The rest stays Markdown: the voice reads tables and lists by their shape (`Spoken`),
    /// skips code, and the preview shows them as they are meant.
    static func readable(_ reply: String) -> String {
        var text = Reply.strip(reply)
        let rules: [(String, String)] = [
            (#"(?m)^::[a-z-]+\{.*\}\s*$"#, ""),            // ::orca-visual{…} and similar
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),                // images
            (#"(?m)^\s*NO_REPLY\s*$"#, ""),                 // a bot's "nothing to say"
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Like `readable`, but a picture the bot put in its reply stays: where it was, Yap says
    /// "Dazu ein Bild: <its description>." and shows it in the notch while that and the
    /// paragraph after it are spoken. Pictures Yap can't find are left out, as before.
    static func narrated(_ reply: String, cwd: String) -> (text: String, visuals: [Visual]) {
        let image = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)"#)
        var text = reply
        var found: [(marker: String, alt: String, source: String)] = []
        for match in image.matches(in: reply, range: NSRange(location: 0, length: (reply as NSString).length)).reversed() {
            let ns = reply as NSString
            let alt = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard let source = location(ns.substring(with: match.range(at: 2)), cwd: cwd) else { continue }
            // A marker no rule touches, on a paragraph of its own; replaced by the words below.
            let marker = "\u{FFFC}\(found.count)\u{FFFC}"
            found.append((marker, alt, source))
            text = (text as NSString).replacingCharacters(in: match.range, with: "\n\n" + marker + "\n\n")
        }
        text = readable(text)
        guard !found.isEmpty else { return (text, []) }
        let english = NLLanguageRecognizer.dominantLanguage(for: text) == .english
        var visuals: [Visual] = []
        for item in found.reversed() {
            let ns = text as NSString
            let at = ns.range(of: item.marker)
            guard at.location != NSNotFound else { continue }
            let alt = item.alt.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            let words = english ? (alt.isEmpty ? "Here's a picture." : "Here's a picture: \(alt).")
                                : (alt.isEmpty ? "Dazu ein Bild." : "Dazu ein Bild: \(alt).")
            text = ns.replacingCharacters(in: at, with: words)
            // Shown while it is announced and while the paragraph after it is spoken.
            let after = text as NSString
            let start = at.location
            var end = start + (words as NSString).length
            let rest = NSRange(location: end, length: after.length - end)
            let next = after.range(of: #"\S[\s\S]*?(?=\n\s*\n|$)"#, options: .regularExpression, range: rest)
            if next.location != NSNotFound, after.substring(with: NSRange(location: end, length: next.location - end))
                .components(separatedBy: "\n").count <= 3 {
                end = NSMaxRange(next)
            }
            // Shift the visuals already placed further down by what the words changed.
            let delta = (words as NSString).length - at.length
            visuals = visuals.map { $0.start > start ? $0.shifted(by: delta) : $0 }
            visuals.append(Visual(kind: .image, source: item.source, caption: alt.isEmpty ? nil : alt,
                                  start: start, length: end - start))
        }
        return (text, visuals.sorted { $0.start < $1.start })
    }

    /// Where a picture is: a URL as it is, a path absolute, from home or from the bot's folder.
    private static func location(_ raw: String, cwd: String) -> String? {
        var raw = raw.removingPercentEncoding ?? raw
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        if raw.hasPrefix("file://") { raw = String(raw.dropFirst(7)) }
        var path = (raw as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = (cwd as NSString).appendingPathComponent(path) }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }
}
