import AppKit

/// Orca's command line: message a chat and learn its title.
enum Orca {
    static let cli = "/Applications/Orca.app/Contents/Resources/bin/orca"
    static let bundleID = "com.stablyai.orca"

    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: cli) }

    /// Sends text to an Orca chat. A busy chat queues it behind its turn, as
    /// if you had typed it; `now` steers the running turn instead.
    static func send(_ text: String, to session: String, now: Bool = false) async -> Bool {
        // As one "--text=…" argument: on its own, a text starting with "--" is taken for a flag.
        var arguments = ["agent", "send", "orca_session_id:" + session, "--text=" + text, "--json"]
        if now { arguments.append("--now") }
        guard let json = await run(arguments) else { return false }
        return json["ok"] as? Bool == true
    }

    /// A chat's title and last reply, as Orca knows them.
    static func chat(_ session: String) async -> (title: String?, lastMessage: String?)? {
        guard let json = await run(["agent", "show", "orca_session_id:" + session, "--json"]),
              let result = json["result"] as? [String: Any],
              let place = (result["places"] as? [[String: Any]])?.first,
              place["kind"] as? String == "chat" else { return nil }
        return (place["title"] as? String, place["lastAssistantMessage"] as? String)
    }

    static func run(_ arguments: [String]) async -> [String: Any]? {
        guard isInstalled else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: cli)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    return continuation.resume(returning: nil)
                }
                // Orca answers within a second; one that hangs must not keep "sending" forever.
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timeout)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeout.cancel()
                continuation.resume(returning: try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
        }
    }

    /// Brings a session to the front, in Orca as close as its CLI allows:
    /// - a bot's chat: exactly that chat (`bot chats open --focus`);
    /// - an agent in a terminal: exactly that tab (`terminal switch`);
    /// - any other chat: its workspace, which Orca opens on the tab you last had there
    ///   (the CLI can't pick a chat tab, nor open a folder workspace that isn't a bot's).
    @MainActor
    static func reveal(_ session: Session) {
        guard let id = session.orca ?? session.orcaCandidate else { return activate(bundleID: session.app) }
        activate(bundleID: session.app ?? bundleID)
        let bot = session.bot.map { ($0.folder as NSString).lastPathComponent }
        Task {
            if let bot, await ok(["bot", "chats", "open", id, "--bot", bot, "--focus", "--json"]) { return }
            guard let json = await run(["agent", "show", "orca_session_id:" + id, "--json"]),
                  let place = ((json["result"] as? [String: Any])?["places"] as? [[String: Any]])?.first else { return }
            if place["kind"] as? String == "terminal", let pane = place["paneKey"] as? String,
               let handle = await terminal(pane: pane),
               await ok(["terminal", "switch", "--terminal", handle, "--json"]) { return }
            if let worktree = place["worktreeId"] as? String, !worktree.hasPrefix("folder:") {
                _ = await run(["worktree", "activate", "--worktree", "id:" + worktree, "--json"])
            }
        }
    }

    /// The handle of the terminal in a pane ("tabId:leafId", as `agent show` gives it).
    private static func terminal(pane: String) async -> String? {
        let parts = pane.split(separator: ":").map(String.init)
        guard parts.count == 2, let json = await run(["terminal", "list", "--json"]),
              let result = json["result"] as? [String: Any],
              let terminals = result["terminals"] as? [[String: Any]] else { return nil }
        return terminals.first { $0["tabId"] as? String == parts[0] && $0["leafId"] as? String == parts[1] }?["handle"] as? String
            ?? terminals.first { $0["tabId"] as? String == parts[0] }?["handle"] as? String
    }

    private static func ok(_ arguments: [String]) async -> Bool {
        await run(arguments)?["ok"] as? Bool == true
    }

    /// Brings the app a session runs in to the front: Orca, a terminal, an editor.
    static func activate(bundleID: String?) {
        guard let bundleID else { return }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
