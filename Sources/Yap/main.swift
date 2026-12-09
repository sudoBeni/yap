import AppKit

let command = CommandLine.arguments.dropFirst().first
let options = Array(CommandLine.arguments.dropFirst(2))

switch command {
// Claude Code runs `Yap hook` at each event: hand it over and exit, before anything else starts.
case "hook":
    Hook.run()

// `Yap check`: asks a fork of each session with open items which of them are done (see Check.swift).
case "check":
    Check.run(options)

// `Yap list | done | add | merge`: open items by hand, for the yap-check skill (see ItemsCommand.swift).
case "list", "done", "add", "merge":
    ItemsCommand.run(command!, options)

// `Yap connect` / `Yap disconnect`: the hooks in Claude's settings, as the menu's button does.
// `Yap remove-yappy`: Yappy's instructions out of the global CLAUDE.md.
case "connect", "disconnect", "remove-yappy":
    MainActor.assumeIsolated {
        let setup = Setup.shared
        switch command {
        case "connect": setup.connect()
        case "disconnect": setup.disconnect()
        default: setup.removeYappyInstructions()
        }
        let failed = setup.error != nil
        setup.refresh()
        print("connected: \(setup.connected) · Yappy instructions: \(setup.yappyInstructions)\(setup.error.map { " · " + $0 } ?? "")")
        exit(failed ? 1 : 0)
    }

// Developer aids: `Yap parse | along | bots | kokoro | share-brief | projects | brief-shot | snapshot`.
case let aid? where Developer.commands.contains(aid):
    Developer.run(aid, options)

default:
    break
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
