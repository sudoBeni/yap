import AppKit
import SwiftUI

/// How a project looks in Yap: its name, color and icon. With Orca, as you set them up there
/// (display name, badge color, emoji or icon); otherwise the folder name and a color of its own.
final class Projects: ObservableObject, @unchecked Sendable {
    static let shared = Projects()

    struct Look {
        var name: String
        var color: Color
        /// An emoji from Orca, else nil.
        var emoji: String?
        /// An SF Symbol standing in for Orca's Lucide icon, else nil.
        var symbol: String?
    }

    private struct OrcaRepo {
        let path: String
        let worktrees: [String]
        let name: String?
        let color: String?
        let emoji: String?
        let lucide: String?
    }

    private let lock = NSLock()
    private var repos: [OrcaRepo] = []
    private var loadedAt: Date?
    /// Bumped when Orca's list comes in, so the views draw again.
    @MainActor @Published private(set) var version = 0

    /// Fetches Orca's projects (on launch, then at most once a minute when asked).
    func refresh() {
        guard Orca.isInstalled else { return }
        lock.lock()
        let fresh = loadedAt.map { Date().timeIntervalSince($0) < 60 } ?? false
        if !fresh { loadedAt = Date() }
        lock.unlock()
        guard !fresh else { return }
        Task {
            guard let json = await Orca.run(["repo", "list", "--json"]),
                  let list = (json["result"] as? [String: Any])?["repos"] as? [[String: Any]] else { return }
            let parsed = list.compactMap { repo -> OrcaRepo? in
                guard let path = repo["path"] as? String else { return nil }
                let icon = repo["repoIcon"] as? [String: Any]
                return OrcaRepo(path: path,
                                worktrees: repo["externalWorktreeInboxBaselinePaths"] as? [String] ?? [],
                                name: repo["displayName"] as? String,
                                color: repo["badgeColor"] as? String,
                                emoji: icon?["type"] as? String == "emoji" ? icon?["emoji"] as? String : nil,
                                lucide: icon?["type"] as? String == "lucide" ? icon?["name"] as? String : nil)
            }
            self.store(parsed)
            await MainActor.run { self.version += 1 }
        }
    }

    private func store(_ parsed: [OrcaRepo]) {
        lock.lock()
        repos = parsed
        lock.unlock()
    }

    /// The look for a project folder (a session's root; a worktree finds its repo).
    func look(_ root: String, fallbackName: String? = nil) -> Look {
        lock.lock()
        let repo = repos.first { $0.path == root }
            ?? repos.first { $0.worktrees.contains(root) }
            ?? repos.filter { root.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        lock.unlock()
        let folder = fallbackName ?? (root as NSString).lastPathComponent
        guard let repo else { return Look(name: folder, color: Self.hashColor(root)) }
        let gray = repo.color.map { ["#737373", "#71717a", "#78716c", "#6b7280", "#64748b"].contains($0.lowercased()) } ?? true
        return Look(name: repo.name ?? folder,
                    color: gray ? Self.hashColor(root) : Color(hex: repo.color!) ?? Self.hashColor(root),
                    emoji: repo.emoji,
                    symbol: repo.lucide.flatMap { Self.symbols[$0] })
    }

    /// The name as it is said: "cheersfeed - app" → "cheersfeed app".
    func spokenName(_ root: String, fallbackName: String) -> String {
        look(root, fallbackName: fallbackName).name
            .replacingOccurrences(of: #"\s+[-–—|/:]\s+"#, with: " ", options: .regularExpression)
    }

    /// A color of its own for a project without one, the same every time.
    static func hashColor(_ key: String) -> Color {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        let hues: [Double] = [0.58, 0.08, 0.83, 0.13, 0.95, 0.48, 0.70, 0.33]
        return Color(hue: hues[Int(hash % UInt64(hues.count))], saturation: 0.55, brightness: 0.95)
    }

    /// Orca's icons are Lucide's; these are the closest SF Symbols. An icon not listed shows as a dot.
    private static let symbols: [String: String] = [
        "SquareTerminal": "terminal", "Terminal": "terminal", "TerminalSquare": "terminal",
        "Code": "chevron.left.forwardslash.chevron.right", "Code2": "chevron.left.forwardslash.chevron.right",
        "CodeXml": "chevron.left.forwardslash.chevron.right", "Braces": "curlybraces",
        "Rocket": "paperplane.fill", "Box": "shippingbox", "Package": "shippingbox", "Sparkles": "sparkles",
        "Sparkle": "sparkle", "Star": "star.fill", "Heart": "heart.fill", "Zap": "bolt.fill", "Flame": "flame.fill",
        "Globe": "globe", "Database": "cylinder", "Server": "server.rack", "Cpu": "cpu", "Brain": "brain",
        "Bot": "cpu", "Book": "book", "BookOpen": "book", "Camera": "camera", "Music": "music.note",
        "Leaf": "leaf.fill", "Gamepad": "gamecontroller", "Gamepad2": "gamecontroller", "Smartphone": "iphone",
        "Laptop": "laptopcomputer", "Monitor": "display", "Cloud": "cloud", "Folder": "folder",
        "FileText": "doc.text", "File": "doc", "Settings": "gearshape", "Wrench": "wrench.and.screwdriver",
        "Hammer": "hammer", "MessageSquare": "message", "MessageCircle": "message", "Mail": "envelope",
        "Calendar": "calendar", "Map": "map", "MapPin": "mappin", "Home": "house", "House": "house",
        "ShoppingCart": "cart", "ShoppingBag": "bag", "Coffee": "cup.and.saucer", "Beer": "mug", "Bug": "ant",
        "Shield": "shield", "Lock": "lock", "Key": "key", "Users": "person.2", "User": "person",
        "Palette": "paintpalette", "Image": "photo", "Video": "video", "Mic": "mic", "Headphones": "headphones",
        "Car": "car", "Plane": "airplane", "Bike": "bicycle", "Dumbbell": "dumbbell", "Trophy": "trophy",
        "Target": "target", "Flag": "flag", "Lightbulb": "lightbulb", "Atom": "atom", "FlaskConical": "flask",
        "GraduationCap": "graduationcap", "Briefcase": "briefcase", "DollarSign": "dollarsign",
        "BarChart": "chart.bar", "BarChart3": "chart.bar", "ChartBar": "chart.bar", "LineChart": "chart.xyaxis.line",
        "Activity": "waveform.path.ecg", "Layers": "square.stack.3d.up", "GitBranch": "arrow.triangle.branch",
        "Puzzle": "puzzlepiece", "Feather": "pencil.tip", "PenTool": "pencil.tip", "Pencil": "pencil",
        "Gem": "diamond", "Crown": "crown", "Anchor": "ferry", "Compass": "safari", "Sun": "sun.max",
        "Moon": "moon", "Waves": "water.waves", "Mountain": "mountain.2", "TreePine": "tree", "Dog": "dog",
        "Cat": "cat", "Fish": "fish", "Bird": "bird", "Gift": "gift", "Bell": "bell", "Clock": "clock",
        "Timer": "timer", "Search": "magnifyingglass", "Eye": "eye", "Wand": "wand.and.stars",
        "Wand2": "wand.and.stars", "Workflow": "flowchart", "Network": "network", "Wifi": "wifi",
        "Radio": "antenna.radiowaves.left.and.right", "Tv": "tv", "Film": "film", "Newspaper": "newspaper",
        "Store": "storefront", "Building": "building.2", "Building2": "building.2", "School": "building.columns",
        "Stethoscope": "stethoscope", "Pill": "pills", "Apple": "applelogo", "Cherry": "leaf",
    ]
}

extension Color {
    /// "#14b8a6"
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

/// A project's face: the bot's picture for a bot, Orca's emoji or icon, else a dot in its color.
struct ProjectIcon: View {
    let root: String
    var bot: Bot?
    var size: CGFloat = 16
    @ObservedObject private var projects = Projects.shared

    var body: some View {
        let look = projects.look(root)
        Group {
            if let bot {
                BotAvatar(bot: bot, size: size)
            } else if let emoji = look.emoji {
                Text(emoji).font(.system(size: size * 0.82))
            } else if let symbol = look.symbol {
                Image(systemName: symbol).font(.system(size: size * 0.68, weight: .semibold)).foregroundStyle(look.color)
            } else {
                Circle().fill(look.color).frame(width: size * 0.5, height: size * 0.5)
            }
        }
        .frame(width: size, height: size)
        .id(projects.version)
    }
}
