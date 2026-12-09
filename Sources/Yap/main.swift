import AppKit
import FluidAudio
import NaturalLanguage

// Claude Code runs `Yap hook` at each event: hand it over and exit, before anything else starts.
if CommandLine.arguments.dropFirst().first == "hook" { Hook.run() }

// `Yap check`: asks a fork of each session with open items which of them are done (see Check.swift).
if CommandLine.arguments.dropFirst().first == "check" { Check.run(Array(CommandLine.arguments.dropFirst(2))) }

// `Yap list | done | add | merge`: open items by hand, for the yap-check skill (see ItemsCommand.swift).
if let command = CommandLine.arguments.dropFirst().first, ["list", "done", "add", "merge"].contains(command) {
    ItemsCommand.run(command, Array(CommandLine.arguments.dropFirst(2)))
}

// Developer aid: `Yap parse < reply.txt` prints what Yap reads from a reply.
if CommandLine.arguments.dropFirst().first == "parse" {
    let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    guard let reply = Reply.parse(text) else {
        print("no Yap block")
        exit(1)
    }
    print("say: \(reply.say)")
    if let brief = reply.brief { print("brief: \(brief)") }
    for item in reply.items { print("\(item.kind): \(item.title)\(item.detail.map { " :: " + $0 } ?? "")") }
    for done in reply.done { print("done: \(done.ref ?? "-") \(done.title) :: \(done.note ?? "")") }
    exit(0)
}

// Developer aid: `Yap along <transcript.jsonl> [language]` prints what reading along would read
// (SKIP: a step text taken for the agent's note to itself, for a user writing in `language`, e.g. de).
if CommandLine.arguments.dropFirst().first == "along", CommandLine.arguments.count > 2 {
    let language = CommandLine.arguments.count > 3 ? NLLanguage(CommandLine.arguments[3]) : nil
    _ = TranscriptTail(path: CommandLine.arguments[2], fromStart: true) { update in
        switch update {
        case .message(let text):
            print((StepFilter.isForYou(text, language: language) ? "STEP: " : "SKIP: ") + text.prefix(120).replacingOccurrences(of: "\n", with: " "))
        case .thinking(let text): print("THINK: " + text.prefix(120).replacingOccurrences(of: "\n", with: " "))
        case .activity: break
        }
    }
    exit(0)
}

// `Yap connect` / `Yap disconnect`: the hooks in Claude's settings, as the menu's button does.
// `Yap remove-yappy`: Yappy's instructions out of the global CLAUDE.md.
if let command = CommandLine.arguments.dropFirst().first, ["connect", "disconnect", "remove-yappy"].contains(command) {
    MainActor.assumeIsolated {
        let setup = Setup.shared
        switch command {
        case "connect": setup.connect()
        case "disconnect": setup.disconnect()
        default: setup.removeYappyInstructions()
        }
        setup.refresh()
        print("connected: \(setup.connected) · Yappy instructions: \(setup.yappyInstructions)\(setup.error.map { " · " + $0 } ?? "")")
    }
    exit(0)
}

// Developer aid: `Yap bots [reply.txt]` lists the Orca bots Yap knows, and what it would say for a reply.
if CommandLine.arguments.dropFirst().first == "bots" {
    for bot in Bot.all() {
        print("\(bot.name) · \(bot.folder) · avatar \(bot.avatar ?? "-") · image \(bot.image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")")
    }
    if CommandLine.arguments.count > 2, let text = try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) {
        print("---\n" + Bot.spoken(text))
    }
    exit(0)
}

/// The process's memory as Activity Monitor shows it.
func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) : 0
}

// Developer aid: `Yap kokoro <out-folder> [voice]` loads Kokoro (downloading it the first time)
// and times a few English sentences, as Yap would speak them.
if CommandLine.arguments.dropFirst().first == "kokoro", CommandLine.arguments.count > 2 {
    let folder = CommandLine.arguments[2]
    let voice = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : Kokoro.defaultVoice
    let done = DispatchSemaphore(value: 0)
    Task {
        var start = Date()
        let manager = KokoroAneManager(version: .v3)
        do {
            try await manager.initialize(prewarm: .stages)
            print(String(format: "load %.2fs", Date().timeIntervalSince(start)))
            for (i, text) in ["I grouped the list by date and left empty rounds grey for now.",
                              "The tests pass, but I haven't looked at it in the simulator yet.",
                              "Attention lets every position look at every other position, weighted by how relevant it is."].enumerated() {
                start = Date()
                let wav = try await manager.synthesize(text: text, voice: voice)
                let audio = Double(wav.count - 44) / 2 / 24_000
                print(String(format: "sentence %d: %.2fs for %.1fs audio", i + 1, Date().timeIntervalSince(start), audio))
                try wav.write(to: URL(fileURLWithPath: folder + "/kokoro-\(i + 1).wav"))
            }
            print(String(format: "memory %.0f MB", footprint() / 1_048_576))
        } catch {
            print("error: \(error)")
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

// Developer aid: `Yap share-brief <page.html>` builds the copy with the voice inside, as "Teilen" does.
if CommandLine.arguments.dropFirst().first == "share-brief", CommandLine.arguments.count > 2 {
    let page = URL(fileURLWithPath: CommandLine.arguments[2])
    let html = (try? String(contentsOf: page, encoding: .utf8)) ?? ""
    func all(_ pattern: String, in text: String, group: Int) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: group), in: text).map { String(text[$0]) }
        }
    }
    let says = all(#"data-say="([^"]*)""#, in: html, group: 1).map { $0.replacingOccurrences(of: "&quot;", with: "\"") }
    let sentences = says.map { all(#"[^.!?…]+[.!?…]+["»”)]?\s*|[^.!?…]+$"#, in: $0, group: 0).map { $0.trimmingCharacters(in: .whitespaces) } }
    var finished = false
    let start = Date()
    Task { @MainActor in
        do {
            let file = try await BriefingExport.withVoice(page, sentences: sentences) { _ in }
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            print(String(format: "%@ · %.1f MB · %.0fs", file.path, Double(size) / 1_048_576, Date().timeIntervalSince(start)))
        } catch {
            print("error: \(error)")
        }
        finished = true
    }
    while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    exit(0)
}

// Developer aid: `Yap projects <folder>…` prints how Yap shows these projects (Orca's name, color, icon).
if CommandLine.arguments.dropFirst().first == "projects" {
    Projects.shared.refresh()
    RunLoop.main.run(until: Date().addingTimeInterval(3))
    for root in CommandLine.arguments.dropFirst(2) {
        let look = Projects.shared.look(root)
        print("\(root) → \(look.name) · emoji \(look.emoji ?? "-") · symbol \(look.symbol ?? "-") · spoken: \(Projects.shared.spokenName(root, fallbackName: look.name))")
    }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "brief-shot", CommandLine.arguments.count > 3 {
    let args = CommandLine.arguments
    MainActor.assumeIsolated {
        BriefShot.run(page: args[2], out: args[3], step: args.count > 4 ? Int(args[4]) : nil,
                      sentence: args.count > 5 ? Int(args[5]) ?? 0 : 0)
    }
}

if CommandLine.arguments.dropFirst().first == "snapshot", CommandLine.arguments.count > 2 {
    MainActor.assumeIsolated { Snapshot.run(into: CommandLine.arguments[2]) }
}

// One Yap at a time: two would both read every summary aloud and draw two islands. The lock is
// the kernel's, so it holds whichever copy of the app (or a dev build) starts, and goes with the process.
let instanceLock = open(Paths.support.appendingPathComponent("app.lock").path, O_CREAT | O_RDWR, 0o600)
if instanceLock >= 0, flock(instanceLock, LOCK_EX | LOCK_NB) != 0 {
    // Already running: hand it what this launch asked for, then go.
    let ask = CommandLine.arguments.contains("--settings") ? "settings" : "menu"
    DistributedNotificationCenter.default().postNotificationName(.init("dev.slackers.yap.show"), object: ask,
                                                                 userInfo: nil, deliverImmediately: true)
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
