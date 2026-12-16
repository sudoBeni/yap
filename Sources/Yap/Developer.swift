import AppKit
import FluidAudio
import NaturalLanguage

/// Developer aids, run from the command line; none of them starts the app.
///
///     Yap parse < reply.txt                           what Yap reads from a reply
///     Yap speak < text.md                             the blocks Yap sees in a text, and what the voice says
///     Yap along <transcript.jsonl> [language]         what reading along would read
///     Yap snapshot <folder>                           the island's views as PNGs, with sample data
///     Yap brief-shot <page.html> <out.png> [step] [sentence]   a briefing page as Yap shows it
///     Yap share-brief <page.html>                     the copy with the voice inside, as "Teilen" does
///     Yap video-brief <page.html>                     the video for the phone, as "Video" does
///     Yap bots [reply.txt]                            the Orca bots Yap knows, and what it would say for a reply
///     Yap projects <folder>…                          how Yap shows these projects (Orca's name, color, icon)
///     Yap kokoro <out-folder> [voice]                 loads Kokoro and times a few sentences
enum Developer {
    static let commands: Set<String> = ["parse", "speak", "along", "snapshot", "brief-shot", "share-brief", "video-brief", "bots", "projects", "kokoro", "titles"]

    static func run(_ command: String, _ arguments: [String]) -> Never {
        switch command {
        case "parse": parse()
        case "speak": speak()
        case "along" where arguments.count >= 1: along(arguments)
        case "snapshot" where arguments.count >= 1:
            Keychain.offline = true
            MainActor.assumeIsolated { Snapshot.run(into: arguments[0]) }
        case "brief-shot" where arguments.count >= 2:
            MainActor.assumeIsolated {
                BriefShot.run(page: arguments[0], out: arguments[1], step: arguments.count > 2 ? Int(arguments[2]) : nil,
                              sentence: arguments.count > 3 ? Int(arguments[3]) ?? 0 : 0)
            }
        case "share-brief" where arguments.count >= 1: shareBrief(arguments[0])
        case "video-brief" where arguments.count >= 1:
            Keychain.offline = true
            MainActor.assumeIsolated { _ = NSApplication.shared.setActivationPolicy(.prohibited) }
            shareBrief(arguments[0], video: true)
        case "bots": bots(reply: arguments.first)
        case "titles":
            // The short names the lists show, for the last entries Yap was told.
            MainActor.assumeIsolated {
                for entry in History.shared.recent.prefix(Int(arguments.first ?? "") ?? 30) {
                    print((entry.headline != nil ? "T " : "  ") + History.label(entry))
                }
            }
            exit(0)
        case "projects": projects(arguments)
        case "kokoro" where arguments.count >= 1: kokoro(folder: arguments[0], voice: arguments.count > 1 ? arguments[1] : Kokoro.defaultVoice)
        default:
            FileHandle.standardError.write(Data("Yap \(command): arguments missing (see Developer.swift)\n".utf8))
            exit(1)
        }
    }

    private static func parse() -> Never {
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        guard let reply = Reply.parse(text) else {
            print("no Yap block")
            exit(1)
        }
        if let title = reply.title { print("title: \(title)") }
        print("say: \(reply.say)")
        let body = Reply.strip(text)
        for show in reply.shows where Visual.resolve(show.target, caption: show.caption, in: body, range: show.range) == nil {
            print("show \(show.target) -> unresolved")
        }
        let resolved = reply.shows.compactMap { Visual.resolve($0.target, caption: $0.caption, in: body, range: $0.range) }
        for visual in Visual.linked(resolved, textLength: (reply.say as NSString).length) {
            let line = (reply.say as NSString).substring(with: visual.range)
            let step = visual.step.map { s in " step \(visual.from.map { "\($0)-" } ?? "")\(s)" } ?? ""
            print("show \(visual.kind)\(step): \(visual.source.prefix(70).replacingOccurrences(of: "\n", with: "⏎")) :: \(visual.caption ?? "")")
            print("   while: \(line.replacingOccurrences(of: "\n", with: " ⏎ "))")
        }
        if let brief = reply.brief { print("brief: \(brief)") }
        for item in Attachment.find(in: body, cwd: FileManager.default.currentDirectoryPath) {
            switch item.kind {
            case .file(let path): print("attach file: \(item.title)  (\(path))")
            case .text(let text, let code): print("attach \(code ? "code" : "text"): \(item.title)  [\(text.count) chars] \(text.prefix(50).replacingOccurrences(of: "\n", with: "⏎"))")
            case .table: print("attach table: \(item.title)")
            }
        }
        for item in reply.items { print("\(item.kind): \(item.title)\(item.detail.map { " :: " + $0 } ?? "")") }
        for done in reply.done { print("done: \(done.ref ?? "-") \(done.title) :: \(done.note ?? "")") }
        exit(0)
    }

    private static func speak() -> Never {
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        for block in Markup(text).blocks {
            switch block.kind {
            case .paragraph: print("[paragraph]")
            case .heading(let level, _): print("[heading \(level)]")
            case .quote: print("[quote]")
            case .list(let items): print("[list, \(items.count) items]")
            case .table(let header, let rows): print("[table, \(header == nil ? "no header" : "header"), \(rows.count) rows]")
            case .code: print("[code]")
            case .rule: print("[rule]")
            }
        }
        print("plain: " + Markup.plain(text))
        for (n, chunk) in Chunker.chunks(from: text).enumerated() {
            print("--- chunk \(n)")
            for sentence in chunk.sentences { print("  " + (chunk.text as NSString).substring(with: sentence.spoken)) }
        }
        exit(0)
    }

    /// SKIP: a step text taken for the agent's note to itself, for a user writing in `language` (e.g. de).
    private static func along(_ arguments: [String]) -> Never {
        let language = arguments.count > 1 ? NLLanguage(arguments[1]) : nil
        _ = TranscriptTail(path: arguments[0], fromStart: true) { update in
            switch update {
            case .message(let text):
                print((StepFilter.isForYou(text, language: language) ? "STEP: " : "SKIP: ") + text.prefix(120).replacingOccurrences(of: "\n", with: " "))
            case .thinking(let text): print("THINK: " + text.prefix(120).replacingOccurrences(of: "\n", with: " "))
            case .interrupted: print("INTERRUPTED")
            case .activity: break
            }
        }
        exit(0)
    }

    private static func bots(reply: String?) -> Never {
        for bot in Bot.all() {
            print("\(bot.name) · \(bot.folder) · avatar \(bot.avatar ?? "-") · image \(bot.image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "none")")
        }
        if let reply, let text = try? String(contentsOfFile: reply, encoding: .utf8) {
            let (spoken, visuals) = Bot.narrated(text, cwd: (reply as NSString).deletingLastPathComponent)
            print("---\n" + spoken)
            for visual in visuals {
                print("--- shows \((visual.source as NSString).lastPathComponent) while: \((spoken as NSString).substring(with: visual.range).replacingOccurrences(of: "\n", with: "⏎"))")
            }
        }
        exit(0)
    }

    private static func projects(_ roots: [String]) -> Never {
        Projects.shared.refresh()
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        for root in roots {
            let look = Projects.shared.look(root)
            print("\(root) → \(look.name) · emoji \(look.emoji ?? "-") · symbol \(look.symbol ?? "-") · spoken: \(Projects.shared.spokenName(root, fallbackName: look.name))")
        }
        exit(0)
    }

    /// Loads Kokoro (downloading it the first time) and times a few English sentences, as Yap would speak them.
    private static func kokoro(folder: String, voice: String) -> Never {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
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

    /// The process's memory as Activity Monitor shows it.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) : 0
    }

    private static func shareBrief(_ path: String, video: Bool = false) -> Never {
        let page = URL(fileURLWithPath: path)
        let html = (try? String(contentsOf: page, encoding: .utf8)) ?? ""
        func all(_ pattern: String, in text: String, group: Int) -> [String] {
            let regex = try! NSRegularExpression(pattern: pattern)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: group), in: text).map { String(text[$0]) }
            }
        }
        let says = all(#"data-say="([^"]*)""#, in: html, group: 1).map { $0.replacingOccurrences(of: "&quot;", with: "\"") }
        let sentences = says.map { all(#"[^.!?…]+[.!?…]+["»”)]?\s*|[^.!?…]+$"#, in: $0, group: 0).map { $0.trimmingCharacters(in: .whitespaces) } }
        nonisolated(unsafe) var finished = false
        let start = Date()
        Task { @MainActor in
            do {
                let file = video
                    ? try await BriefingVideo.make(page, sentences: sentences) { print($0) }
                    : try await BriefingExport.withVoice(page, sentences: sentences) { _ in }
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
}
