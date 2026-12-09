import Foundation

/// Connects Yap to Claude Code: a hook entry per event in
/// `~/.claude/settings.json`, marked `# yap`, so it can be found and removed
/// again without touching anything else there. No CLAUDE.md is changed; the
/// instructions come with the hook at each session's start.
@MainActor
final class Setup: ObservableObject {
    static let shared = Setup()

    @Published private(set) var connected = false
    /// The global CLAUDE.md still has Yappy's instructions.
    @Published private(set) var yappyInstructions = false
    @Published private(set) var error: String?

    private static let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    private static let settingsFile = claude.appendingPathComponent("settings.json")
    private static let memoryFile = claude.appendingPathComponent("CLAUDE.md")
    private static let yappyMarkers = ("<!-- yappy:begin -->", "<!-- yappy:end -->")

    /// The installed app if there is one, so a build run from elsewhere doesn't
    /// leave hooks pointing into a build folder.
    static var executable: String {
        let installed = "/Applications/Yap.app/Contents/MacOS/Yap"
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return Bundle.main.executablePath ?? installed
    }

    static var command: String { "'\(executable)' hook \(Hook.marker)" }

    func refresh() {
        let hooks = (Self.readSettings()?["hooks"] as? [String: Any]) ?? [:]
        connected = Hook.events.allSatisfy { event in
            Self.entries(hooks[event]).contains { Self.isOurs($0) && Self.commands($0).contains(Self.command) }
        }
        let memory = (try? String(contentsOf: Self.memoryFile, encoding: .utf8)) ?? ""
        yappyInstructions = memory.contains(Self.yappyMarkers.0)
    }

    func connect() {
        error = nil
        // A settings file Yap can't read is left alone: written anew, everything else in it would be gone.
        guard !FileManager.default.fileExists(atPath: Self.settingsFile.path) || Self.readSettings() != nil else {
            error = "~/.claude/settings.json ist kein gültiges JSON. Bring es in Ordnung, dann nochmal verbinden."
            return
        }
        do {
            var settings = Self.readSettings() ?? [:]
            var hooks = settings["hooks"] as? [String: Any] ?? [:]
            for event in Hook.events {
                // Ours replaced (a moved app gets its new path), everything else kept.
                var entries = Self.entries(hooks[event]).filter { !Self.isOurs($0) }
                var entry: [String: Any] = ["hooks": [["type": "command", "command": Self.command, "timeout": 5]]]
                if event == "Notification" { entry["matcher"] = "permission_prompt|elicitation_dialog" }
                entries.append(entry)
                hooks[event] = entries
            }
            settings["hooks"] = hooks
            try Self.writeSettings(settings)
            Self.installSkills()
        } catch {
            self.error = "Konnte die Claude-Einstellungen nicht schreiben: \(error.localizedDescription)"
        }
        refresh()
    }

    func disconnect() {
        guard var settings = Self.readSettings(), var hooks = settings["hooks"] as? [String: Any] else { return }
        for (event, value) in hooks {
            let entries = Self.entries(value).filter { !Self.isOurs($0) }
            hooks[event] = entries.isEmpty ? nil : entries
        }
        settings["hooks"] = hooks
        try? Self.writeSettings(settings)
        refresh()
    }

    /// Takes Yappy's block out of the global CLAUDE.md (a copy of the file stays next to it).
    func removeYappyInstructions() {
        guard var text = try? String(contentsOf: Self.memoryFile, encoding: .utf8),
              let start = text.range(of: Self.yappyMarkers.0),
              let end = text.range(of: Self.yappyMarkers.1, range: start.upperBound..<text.endIndex) else { return }
        try? text.write(to: Self.memoryFile.appendingPathExtension("before-yap"), atomically: true, encoding: .utf8)
        text.removeSubrange(start.lowerBound..<end.upperBound)
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try? (text.isEmpty ? "" : text + "\n").write(to: Self.memoryFile, atomically: true, encoding: .utf8)
        refresh()
    }

    // MARK: Skill

    /// Yap's skills, shipped in the app, into Claude's skills folder (updated on each connect).
    static let skills = ["yap-briefing", "yap-tour", "yap-check"]

    static func installSkills() {
        let fm = FileManager.default
        for name in skills {
            guard let source = Bundle.main.url(forResource: name, withExtension: nil) else { continue }
            let target = claude.appendingPathComponent("skills/" + name)
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: source, to: target)
        }
    }

    // MARK: settings.json

    private static func readSettings() -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsFile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func writeSettings(_ settings: [String: Any]) throws {
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        // The first time, keep a copy of the file as it was.
        let backup = settingsFile.appendingPathExtension("before-yap")
        if FileManager.default.fileExists(atPath: settingsFile.path), !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: settingsFile, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: settings,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsFile, options: .atomic)
    }

    private static func entries(_ value: Any?) -> [[String: Any]] {
        value as? [[String: Any]] ?? []
    }

    private static func commands(_ entry: [String: Any]) -> [String] {
        (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
    }

    private static func isOurs(_ entry: [String: Any]) -> Bool {
        commands(entry).contains { $0.hasSuffix(Hook.marker) }
    }
}
