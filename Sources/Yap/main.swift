import AppKit
import NaturalLanguage

// Claude Code runs `Yap hook` at each event: hand it over and exit, before anything else starts.
if CommandLine.arguments.dropFirst().first == "hook" { Hook.run() }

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

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
