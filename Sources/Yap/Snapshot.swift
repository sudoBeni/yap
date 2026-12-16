import AppKit
import SwiftUI
import WebKit

/// Developer aid: `Yap snapshot <folder>` renders the island's views with
/// sample data to PNGs, to look at the design without a screen recording.
@MainActor
enum Snapshot {
    static func run(into folder: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let session = Session(id: "s1", cwd: "/x/beerapp", root: "/x/beerapp", title: "Runden-Ansicht aufräumen",
                              orca: "o1", app: Orca.bundleID, state: .done)
        let items = [
            OpenItem(kind: .decision, title: "Leere Runden ausblenden oder grau zeigen?",
                     detail: "A: ausblenden, ruhiger, aber man sieht nicht, dass es sie gibt. B: grau, ehrlicher. Ich empfehle B.",
                     root: "/x/beerapp", sessionID: "s1"),
            OpenItem(kind: .todo, title: "Im Simulator die neue Liste ansehen", detail: "iPhone 17, Tab Runden",
                     root: "/x/beerapp", sessionID: "s1"),
            OpenItem(kind: .decision, title: "Port für den Dev-Server?", detail: "3000 ist belegt; 3001 oder 5173.",
                     root: "/x/yap", sessionID: "s2"),
            OpenItem(kind: .todo, title: "Alte Icons löschen", created: Date().addingTimeInterval(-12 * 24 * 3600),
                     root: "/x/beerapp", sessionID: "s0", sessionTitle: "Icons erneuern"),
        ]
        Items.shared.preview(items)
        Agents.shared.preview([
            session,
            Session(id: "s2", cwd: "/x/yap", root: "/x/yap", title: "Hook testen", orca: nil, app: nil, state: .waiting),
            Session(id: "s3", cwd: "/x/website", root: "/x/website", title: "Neue Startseite", state: .working),
        ])
        let text = "Du wolltest die Runden-Ansicht aufräumen. Ich habe die Liste nach Datum gruppiert und leere Runden vorerst grau gelassen. Die Tests laufen durch, im Simulator habe ich es noch nicht angeschaut. Offen ist, ob leere Runden ganz verschwinden sollen."
        let ns = text as NSString
        Reader.shared.preview(.init(kind: .summary, text: text, session: session, items: [items[0].id, items[1].id]),
                              sentence: ns.range(of: "Ich habe die Liste nach Datum gruppiert und leere Runden vorerst grau gelassen."),
                              word: ns.range(of: "gruppiert"), progress: 0.36)

        let yap = Session(id: "s2", cwd: "/x/yap", root: "/x/yap", title: "Hook testen", orca: nil, app: nil, state: .done)
        let web = Session(id: "s3", cwd: "/x/website", root: "/x/website", title: "Neue Startseite", state: .done)
        Reader.shared.previewInbox([
            .init(kind: .summary, text: "Der Hook läuft jetzt in zehn Millisekunden durch.", session: yap),
            .init(kind: .summary, text: "Die Startseite ist fertig, offen ist nur noch das Logo.", session: web),
            .init(kind: .summary, text: "Die Tests für den Hook sind grün.", session: yap),
        ])
        let now = Date()
        func entry(_ minutes: Double, _ root: String, _ title: String?, _ text: String, heard: Bool = true,
                   headline: String? = nil) -> History.Entry {
            History.Entry(date: now.addingTimeInterval(-minutes * 60), root: root, cwd: root, sessionID: nil,
                          title: title, text: text, heard: heard, headline: headline)
        }
        History.shared.preview([
            entry(60 * 26, "/x/beerapp", "Runden-Ansicht", "Gestern habe ich die Datenbank auf die neue Struktur umgezogen."),
            entry(90, "/x/website", "Neue Startseite", "Das Menü klappt jetzt auf dem Handy richtig auf."),
            entry(40, "/x/beerapp", "Runden-Ansicht aufräumen", "Die Liste ist jetzt nach Datum gruppiert, die Tests laufen durch.",
                  headline: "Runden nach Datum gruppiert"),
            entry(20, "/x/beerapp", "Runden-Ansicht aufräumen", "Du hast gefragt, ob leere Runden verschwinden sollen. Ich habe sie grau gelassen.", heard: false),
            entry(12, "/x/yap", "Hook testen", "Der Hook läuft jetzt in zehn Millisekunden durch.", heard: false),
            entry(8, "/x/website", "Neue Startseite", "Die Startseite ist fertig, offen ist nur noch das Logo.", heard: false),
            entry(3, "/x/yap", "Hook testen", "Die Tests für den Hook sind grün.", heard: false),
        ])
        render(ReadingView(), width: Island.readingWidth, to: folder + "/reading.png")
        render(MenuView(), width: Island.menuWidth, to: folder + "/menu.png")
        render(MenuView(unfolded: "/x/beerapp"), width: Island.menuWidth, to: folder + "/menu-project.png")
        let bot = "Damit sind **5 Formulare** bereit:\n\n| Rechnung | Betrag | Fällig |\n|---|---:|---|\n| SVRI 2627020 | 10'910.00 | 06.12. (überfällig) |\n| Swiss Volley 144483 | 6'750.00 | 17.12. |\n| ERIMA RCH26-011565 | 153.50 | |\n\nNoch offen:\n- **Telefon:** ein Pflichtfeld, deine Nummer reicht.\n- **IBAN:** steht im Spesenformular.\n\n```\nyap speak < reply.md\n```"
        let table = bot as NSString
        Reader.shared.preview(.init(kind: .summary, text: bot, session: session),
                              sentence: table.range(of: "| Swiss Volley 144483 | 6'750.00 | 17.12. |"), word: NSRange(location: NSNotFound, length: 0),
                              progress: 0.4)
        render(ReadingView(), width: Island.readingWidth, to: folder + "/reading-table.png")
        let wide = "| Tab | Absender | Beleg | Betrag | Status |\n|---|---|---|---|---|\n| 1 | Tanja Burri | Swiss Volley 144483 | 6750.00 | offen |\n| 2 | Sara Mattmann | ERIMA RCH26-011565 | 153.50 | bezahlt |"
        Reader.shared.preview(.init(kind: .summary, text: wide, session: session),
                              sentence: (wide as NSString).range(of: "| 2 | Sara"), word: NSRange(location: NSNotFound, length: 0), progress: 0.5)
        render(ReadingView(), width: Island.readingWidth, to: folder + "/reading-wide.png")
        // A summary showing a table from its reply while one of its lines is spoken.
        let said = "Du wolltest wissen, welche Rechnungen offen sind.\n\nWie in der Tabelle zu sehen, ist SVRI die grösste und schon überfällig."
        let line = (said as NSString).range(of: "Wie in der Tabelle zu sehen, ist SVRI die grösste und schon überfällig.")
        let shown = Visual(kind: .table, source: "| Rechnung | Betrag | Fällig |\n|---|---:|---|\n| SVRI 2627020 | 10'910.00 | 06.12. |\n| Swiss Volley 144483 | 6'750.00 | 17.12. |",
                           caption: "Die offenen Rechnungen", start: line.location, length: line.length)
        Reader.shared.preview(.init(kind: .summary, text: said, session: session, visuals: [shown]),
                              sentence: line, word: (said as NSString).range(of: "grösste"), progress: 0.6)
        render(ReadingView(), width: Island.readingWidth, to: folder + "/reading-visual.png")
        // Small diagrams a session describes in one line, on their second step.
        let diagrams = ["flow Formular -> Passwort prüfen -> Token -> Dashboard",
                        "seq Browser > Server: E-Mail und Passwort; Server > Datenbank: Hash prüfen; Server > Browser: Session-Cookie",
                        "vs Vorher: jede Anfrage fragt die Datenbank | Nachher: Token im Cookie, keine Abfrage",
                        "flow Hook schreibt ins Postfach -> Yap liest die Antwort -> Block wird geparst -> Stimme spricht -> Punkte landen im Menü"]
        render(VStack(spacing: 22) {
            ForEach(diagrams, id: \.self) { source in
                VisualStage(visual: Visual(kind: .diagram, source: source, caption: nil, start: 0, length: 1, step: 2))
            }
        }.padding(18), width: Island.readingWidth, to: folder + "/diagrams.png")
        // Folded in focus mode: the word runs under the notch, the table under it.
        if let visual = Reader.shared.visual {
            render(VStack(spacing: 0) {
                FocusReading(width: 396, maxSize: 12, compact: true).padding(.bottom, 7)
                VisualStage(visual: visual, maxHeight: 200).padding(.horizontal, 12).padding(.bottom, 10)
            }, width: 420, to: folder + "/focus-ticker.png")
        }
        // What a reply holds besides what is said: files, a drafted text, the whole reply.
        let reply = "Die Datenanfrage ist fertig: `/Applications/Yap.app` und `/Users`.\n\nDie Nachricht:\n\n> **Betreff:** Daten für die BAA\n>\n> Hallo Anna\n>\n> Der Prototyp läuft. Für den nächsten Schritt bräuchte ich etwa 100 Aufnahmen mit korrigierten Transkripten, am liebsten per privatem Blob-Container in der Schweiz.\n>\n> Liebe Grüsse"
        let held = Attachment.find(in: reply, cwd: "/")
        Reader.shared.preview(.init(kind: .summary, text: said, session: session, body: reply, attachments: held),
                              sentence: line, word: (said as NSString).range(of: "grösste"), progress: 0.6)
        render(ReadingView(), width: Island.readingWidth, to: folder + "/reading-attachments.png")
        // Dragged away from the notch: the reading as a card of its own.
        render(FloatView().fixedSize(), width: Island.readingWidth, to: folder + "/float.png", plain: true)
        render(AttachmentsBar(attachments: held, body: reply, open: held.first { $0.title == "Die Nachricht" }?.id).padding(18),
               width: Island.readingWidth, to: folder + "/attachments-open.png")
        render(FocusWordView(text: text, word: ns.range(of: "gruppiert"), sentence: ns.range(of: "Ich habe die Liste nach Datum gruppiert und leere Runden vorerst grau gelassen."),
                             width: Island.menuWidth - 40, maxSize: 30).padding(20), width: Island.menuWidth, to: folder + "/focus.png")
        let big: [(Island.Page, String)] = [(.new, "big-new"), (.open, "big-open"), (.project("/x/beerapp"), "big-project"),
                                            (.history, "big-history"), (.briefings, "big-briefings")]
        Items.shared.setAnswer(items[2].id, "5173")
        for (page, name) in big {
            Island.shared.open(page)
            render(BigView(), width: Island.shared.bigSize.width, to: folder + "/\(name).png")
        }
        exit(0)
    }

    private static func render<V: View>(_ view: V, width: CGFloat, to path: String, plain: Bool = false) {
        let ear: CGFloat = 14
        let reading = V.self == ReadingView.self
        let root = plain ? AnyView(view.padding(30).background(Color(white: 0.55)).environment(\.colorScheme, .dark).tint(.accent)) : AnyView(VStack(spacing: 0) {
            HStack {
                if reading {
                    NotchControls.Left()
                    Spacer(minLength: 200)
                    NotchControls.Right()
                } else {
                    YapMark(size: 15, speaking: false, color: .accent).frame(width: 24)
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            view
        }
        .frame(width: width)
        .padding(.horizontal, ear)
        .background(NotchShape(ear: ear, radius: 24).fill(.black))
        .padding(20)
        .background(Color(white: 0.55))
        .environment(\.colorScheme, .dark)
        .tint(.accent))

        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // Views that measure themselves (the reading preview) settle after the first pass.
        let settled = host.fittingSize
        if settled != size {
            window.setContentSize(settled)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}

/// Developer aid: `Yap brief-shot <page.html> <out.png> [step] [sentence]` renders a briefing page
/// as Yap's window shows it, at a step, with the dot where it would point.
@MainActor
enum BriefShot {
    static func run(page: String, out: String, step: Int?, sentence: Int) -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1040, height: 780))
        // Far off screen, so nothing flashes while a session checks its page (animations are off below,
        // so an off-screen window shows the same thing).
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1040, height: 780), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.contentView = web
        window.orderFrontRegardless()
        let url = URL(fileURLWithPath: page)
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        while web.isLoading { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        // A hidden window gets no animation frames, so show every animation at its end state.
        var script = "document.body.classList.add('window','yap');"
            + "const s=document.createElement('style');s.textContent='*{transition:none!important;animation:none!important}';document.head.appendChild(s);"
        if let step { script += "yapGo(\(step), \(sentence)); yapState('speaking');" }
        web.evaluateJavaScript(script)
        RunLoop.main.run(until: Date().addingTimeInterval(2.2))
        var done = false
        web.takeSnapshot(with: nil) { image, _ in
            if let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        exit(0)
    }
}
