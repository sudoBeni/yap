import Foundation

/// `Yap check`: finds out which open items are already done, by asking the sessions that wrote them.
///
/// For each session with open items, Claude resumes it as a fork (`--resume … --fork-session`) in the
/// folder it ran in (its worktree), headless and read-only, and answers one question: which of these
/// are finished? The fork sees the whole conversation and the repository, so it knows what was meant.
/// The session itself stays as it was: the fork gets a new id, isn't saved, and Yap's hook ignores it.
/// Items the fork reports done (with evidence) are ticked off in Yap.
///
///     Yap check [--dry-run] [--root <repo>] [--session <id>] [--model <model>]
enum Check {
    struct Verdict: Decodable {
        let ref: String
        let done: Bool
        let evidence: String?
    }

    static func run(_ arguments: [String]) -> Never {
        var dryRun = false
        var root: String?
        var sessionFilter: String?
        var model: String?
        var i = 0
        while i < arguments.count {
            switch arguments[i] {
            case "--dry-run": dryRun = true
            case "--root" where i + 1 < arguments.count: i += 1; root = Paths.root(of: arguments[i])
            case "--session" where i + 1 < arguments.count: i += 1; sessionFilter = arguments[i]
            case "--model" where i + 1 < arguments.count: i += 1; model = arguments[i]
            default: break
            }
            i += 1
        }

        let open = ItemFile.load().filter { $0.isOpen && (root == nil || $0.root == root) }
        guard !open.isEmpty else {
            print("Keine offenen Punkte.")
            exit(0)
        }
        guard let claude = findClaude() else {
            print("claude nicht gefunden (PATH, ~/.local/bin, /opt/homebrew/bin).")
            exit(1)
        }

        var bySession: [String: [OpenItem]] = [:]
        var order: [String] = []
        var without: [OpenItem] = []
        for item in open {
            guard let session = item.sessionID else { without.append(item); continue }
            if let sessionFilter, session != sessionFilter { continue }
            if bySession[session] == nil { order.append(session) }
            bySession[session, default: []].append(item)
        }

        var closed = 0
        var stillOpen = 0
        for session in order {
            let items = bySession[session]!
            let name = items[0].sessionTitle ?? items[0].project
            guard let cwd = folder(of: session) else {
                print("· \(name): Session nicht gefunden, \(items.count) Punkte übersprungen")
                continue
            }
            guard FileManager.default.fileExists(atPath: cwd) else {
                print("· \(name): Ordner \(cwd) gibt es nicht mehr, \(items.count) Punkte übersprungen")
                continue
            }
            print("· \(name) (\(cwd)): \(items.count) Punkte, frage einen Fork der Session …")
            fflush(stdout)
            guard let verdicts = ask(claude: claude, session: session, cwd: cwd, items: items, model: model) else {
                print("  keine brauchbare Antwort, übersprungen")
                continue
            }
            for item in items {
                guard let verdict = verdicts.first(where: { normalize($0.ref) == item.ref }) else {
                    stillOpen += 1
                    continue
                }
                if verdict.done {
                    closed += 1
                    print("  ✓ \(item.ref) \(item.title)" + (verdict.evidence.map { " — \($0)" } ?? ""))
                } else {
                    stillOpen += 1
                    print("  ○ \(item.ref) \(item.title)" + (verdict.evidence.map { " — \($0)" } ?? ""))
                }
            }
            if !dryRun {
                let done = Dictionary(verdicts.filter(\.done).map { (normalize($0.ref), $0.evidence) }, uniquingKeysWith: { a, _ in a })
                ItemFile.update { all in
                    for index in all.indices where all[index].isOpen && all[index].sessionID == session {
                        guard let evidence = done[all[index].ref] else { continue }
                        all[index].state = .done
                        all[index].doneNote = "Geprüft: " + (evidence ?? "erledigt")
                        all[index].closed = Date()
                    }
                }
            }
        }
        if !without.isEmpty { print("· \(without.count) Punkte ohne Session übersprungen") }
        if closed > 0, !dryRun { ItemsCommand.notifyApp() }
        print(dryRun ? "Ergebnis (nichts geändert): \(closed) erledigt, \(stillOpen) offen."
                     : "Fertig: \(closed) abgehakt, \(stillOpen) noch offen.")
        exit(0)
    }

    private static func normalize(_ ref: String) -> String {
        let r = ref.trimmingCharacters(in: .whitespaces).lowercased()
        return r.hasPrefix("#") ? r : "#" + r
    }

    /// The folder a session ran in, from its transcript.
    static func folder(of session: String) -> String? {
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            let file = dir.appendingPathComponent(session + ".jsonl")
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let head = String(decoding: handle.readData(ofLength: 400_000), as: UTF8.self)
            for line in head.split(separator: "\n") where line.contains("\"cwd\"") {
                if let data = line.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let cwd = object["cwd"] as? String {
                    return cwd
                }
            }
        }
        return nil
    }

    private static func findClaude() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in path + ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"] {
            let candidate = dir + "/claude"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func prompt(_ items: [OpenItem]) -> String {
        var lines = [
            "Yap-Check: Du bist eine Kopie dieser Session und sollst nur nachsehen, welche der offenen Punkte unten schon erledigt sind.",
            "Ändere nichts: keine Dateien bearbeiten, nichts committen, nichts starten. Lies den Code, git log, git status und git diff und denk an diese Unterhaltung.",
            "Erledigt heißt: im Repository oder in dieser Unterhaltung klar sichtbar getan (eine Entscheidung: beantwortet und umgesetzt; ein Todo des Users: er hat es bestätigt oder es ist am Stand erkennbar). Im Zweifel: nicht erledigt.",
            "",
            "Offene Punkte:",
        ]
        for item in items {
            var line = "- \(item.ref) \(item.kind == .todo ? "todo" : "decide"): \(item.title)"
            if let detail = item.detail { line += " :: \(detail)" }
            if let answer = item.answer { line += " (Antwort: \(answer))" }
            lines.append(line)
        }
        lines += [
            "",
            "Antworte nur mit einem JSON-Array, ohne Yap-Block und ohne anderen Text, ein Eintrag pro Punkt:",
            ##"[{"ref": "#ab12", "done": true, "evidence": "ein kurzer Satz, woran du es siehst"}]"##,
        ]
        return lines.joined(separator: "\n")
    }

    /// Runs the fork and reads its verdicts.
    private static func ask(claude: String, session: String, cwd: String, items: [OpenItem], model: String?) -> [Verdict]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: claude)
        var arguments = [
            "-p", prompt(items),
            "--resume", session, "--fork-session", "--no-session-persistence",
            "--output-format", "json",
            "--allowedTools", "Read", "Grep", "Glob",
            "Bash(git log:*)", "Bash(git status:*)", "Bash(git diff:*)", "Bash(git show:*)", "Bash(ls:*)",
            "--disallowedTools", "Edit", "Write", "NotebookEdit", "Agent",
        ]
        if let model { arguments += ["--model", model] }
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        env["YAP_CHECK"] = "1"   // Yap's hook stays out of the fork's way: nothing is read aloud or recorded.
        for key in env.keys where key.hasPrefix("ORCA_") || key == "CLAUDE_CODE_ENTRYPOINT" || key == "CLAUDECODE" {
            env[key] = nil
        }
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Reading while it runs, so a long answer doesn't fill the pipe and stall it.
        var data = Data()
        let reader = DispatchQueue(label: "check.read")
        let finished = DispatchSemaphore(value: 0)
        reader.async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            finished.signal()
        }
        if finished.wait(timeout: .now() + 600) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] as? String else { return nil }
        return verdicts(in: result)
    }

    /// The JSON array in the fork's answer (it may still add a word or a Yap block around it).
    static func verdicts(in text: String) -> [Verdict]? {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end else { return nil }
        var candidate = String(text[start...end])
        // A Yap block after the array could hold a "]": cut at the first array that parses.
        while true {
            if let parsed = try? JSONDecoder().decode([Verdict].self, from: Data(candidate.utf8)) { return parsed }
            guard let cut = candidate.dropLast().lastIndex(of: "]") else { return nil }
            candidate = String(candidate[...cut])
        }
    }
}
