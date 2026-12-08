import AppKit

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

    /// A bot reply as it should be heard: without code blocks, inline visuals,
    /// link targets and a Yap block; Markdown marks go in the chunker's cleanup.
    static func spoken(_ reply: String) -> String {
        var text = Reply.strip(reply)
        let rules: [(String, String)] = [
            (#"(?s)```.*?```"#, ""),                       // code blocks
            (#"(?m)^::[a-z-]+\{.*\}\s*$"#, ""),            // ::orca-visual{…} and similar
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),                // images
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),             // links: the text only
            (#"https?://\S+"#, ""),                        // bare URLs
            (#"(?m)^\s*\|?\s*:?-{3,}.*$"#, ""),            // table rules
            (#"(?m)^#+\s*"#, ""),                          // heading marks
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
