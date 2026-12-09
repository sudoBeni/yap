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

    /// Brings a session to the front. In Orca: its workspace (Orca opens it with the
    /// tab you last had there; the CLI can't pick a single chat tab yet).
    @MainActor
    static func reveal(_ session: Session) {
        guard let id = session.orca ?? session.orcaCandidate else { return activate(bundleID: session.app) }
        activate(bundleID: session.app ?? bundleID)
        Task {
            guard let json = await run(["agent", "show", "orca_session_id:" + id, "--json"]),
                  let result = json["result"] as? [String: Any],
                  let worktree = (result["places"] as? [[String: Any]])?.first?["worktreeId"] as? String else { return }
            _ = await run(["worktree", "activate", "--worktree", "id:" + worktree, "--json"])
        }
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
