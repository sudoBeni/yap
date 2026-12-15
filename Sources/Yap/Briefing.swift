import AppKit
import Combine
import WebKit

/// A narrated briefing (the yap-briefing skill): an HTML page with steps,
/// each carrying what the voice says while it is shown. Yap opens it in the
/// big island and waits; when you press play (on the page or below it), Yap reads
/// the steps and the page follows the voice, with Yap's dot pointing at what
/// each sentence is about. Pause, jump to a step, play again whenever you like.
@MainActor
final class Briefing: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = Briefing()

    struct Recent: Codable, Identifiable, Equatable {
        var path: String
        var title: String
        var date: Date
        /// The project it came from: its name, and its repository (as the menu groups by it).
        var project: String?
        var root: String?
        var id: String { path }
    }

    /// A page's own title (what it is about), else what's given.
    private static func title(of path: String, fallback: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(BriefingExport.pageTitle) ?? fallback
    }

    /// The last briefings, newest first, to open again from the menu.
    @Published private(set) var recent: [Recent] = []

    /// The page the big island shows; it lives on while the island is closed, so the voice goes on.
    private(set) var web: WKWebView?
    /// The briefing open in the island.
    @Published private(set) var url: URL?
    @Published private(set) var title: String?
    @Published private(set) var steps: [String] = []
    /// The step the voice is at, -1 before it starts.
    @Published private(set) var step = -1
    /// While sharing: how far the copy with the voice is, or why it failed.
    @Published private(set) var shareStatus: String?
    private var session: Session?
    private var sentence = -1
    private var subscriptions: Set<AnyCancellable> = []
    private var sharing = false
    /// A share waiting for its page to load: the copy with the voice, or the video.
    private var shareWhenLoaded: ShareKind?

    enum ShareKind { case page, video }

    private override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "recentBriefings"),
           let list = try? JSONDecoder().decode([Recent].self, from: data) {
            recent = list.filter { FileManager.default.fileExists(atPath: $0.path) }
            // Briefings from before the archive: keep them too, before their chat goes.
            recent = recent.map { Recent(path: BriefingExport.keep(URL(fileURLWithPath: $0.path)).path, title: $0.title, date: $0.date, project: $0.project, root: $0.root) }
        }
        // Named by what they are about (older entries were named by the chat), and every page in the
        // archive is listed, also ones the list had already let go.
        recent = recent.map { var r = $0; r.title = Self.title(of: r.path, fallback: r.title); return r }
        let listed = Set(recent.map(\.path))
        let archived = ((try? FileManager.default.contentsOfDirectory(at: BriefingExport.folder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "html" && !$0.lastPathComponent.contains("(mit Ton)") && !listed.contains($0.path) }
        for file in archived {
            let date = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            recent.append(Recent(path: file.path, title: Self.title(of: file.path, fallback: file.deletingPathExtension().lastPathComponent), date: date))
        }
        recent.sort { $0.date > $1.date }
        saveRecent()
        collectStray()
        findProjects()
        // The page shows whether Yap is speaking, paused or done.
        let reader = Reader.shared
        Publishers.CombineLatest3(reader.$isActive, reader.$isPaused, reader.$isLoading)
            .combineLatest(reader.$current.map { $0?.kind == .briefing })
            .sink { [weak self] state, briefing in
                let (active, paused, loading) = state
                self?.update(state: briefing && active ? (paused ? "paused" : loading ? "loading" : "speaking") : "idle")
            }
            .store(in: &subscriptions)
    }

    /// Where Orca keeps the pages its chats show.
    static let chatScratch = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/orca/chat-scratch", isDirectory: true)

    /// A Yap page (briefing or tour) a reply shows inline in its Orca chat, found by its file name.
    static func visualPage(in reply: String) -> URL? {
        guard let range = reply.range(of: #"::orca-visual\{[^}]*file="([^"]+)""#, options: .regularExpression) else { return nil }
        let match = String(reply[range])
        guard let name = match.range(of: #"(?<=file=")[^"]+"#, options: .regularExpression).map({ String(match[$0]) }) else { return nil }
        let candidates = ((try? FileManager.default.contentsOfDirectory(at: chatScratch, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.appendingPathComponent(name) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        let newest = candidates.max {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                < (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
        }
        guard let newest, isYapPage(newest) else { return nil }
        return newest
    }

    private static func isYapPage(_ url: URL) -> Bool {
        (try? String(contentsOf: url, encoding: .utf8))?.contains("yapSteps") == true
    }

    /// Yap pages that never reached the archive (a bot's, or from before it): kept now.
    private func collectStray() {
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(at: Self.chatScratch, includingPropertiesForKeys: nil)) ?? [])
            + [Paths.support.appendingPathComponent("briefings")]
        let archived = ((try? fm.contentsOfDirectory(at: BriefingExport.folder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .compactMap { html in html.range(of: #"(?<=<!-- yap-source: ).*(?= -->)"#, options: .regularExpression).map { String(html[$0]) } }
        let known = Set(archived + recent.map(\.path))
        for folder in folders {
            for page in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where page.pathExtension == "html" && !known.contains(page.path) && Self.isYapPage(page) {
                let kept = BriefingExport.keep(page)
                let date = (try? page.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                recent.removeAll { $0.path == kept.path }
                recent.append(Recent(path: kept.path, title: Self.title(of: kept.path, fallback: page.deletingPathExtension().lastPathComponent), date: date))
            }
        }
        recent.sort { $0.date > $1.date }
        saveRecent()
    }

    /// Briefings that don't know their project yet: the hook's events tell which session
    /// showed or named the page.
    private func findProjects() {
        guard recent.contains(where: { $0.root == nil }),
              let events = try? String(contentsOf: Paths.inbox, encoding: .utf8) else { return }
        var sources: [String: String] = [:]  // archived path → original page
        for item in recent where item.root == nil {
            guard let html = try? String(contentsOfFile: item.path, encoding: .utf8),
                  let range = html.range(of: #"(?<=<!-- yap-source: ).*(?= -->)"#, options: .regularExpression) else { continue }
            sources[item.path] = String(html[range])
        }
        var roots: [String: String] = [:]    // original page → root
        for line in events.split(separator: "\n") where line.contains("\"Stop\"") {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = event["last_assistant_message"] as? String, let root = event["root"] as? String else { continue }
            for source in sources.values {
                let name = (source as NSString).lastPathComponent
                if message.contains(source) || message.contains("file=\"\(name)\"") { roots[source] = root }
            }
        }
        var changed = false
        for index in recent.indices where recent[index].root == nil {
            guard let source = sources[recent[index].path], let root = roots[source] else { continue }
            recent[index].root = root
            recent[index].project = Bot.at(root)?.name ?? Projects.shared.look(root, fallbackName: (root as NSString).lastPathComponent).name
            changed = true
        }
        if changed { saveRecent() }
    }

    /// A new briefing from a session: open it, ready to play.
    func present(_ source: URL, session: Session) {
        self.session = session
        // Kept in ~/Documents/Yap Briefings, so it outlives the chat it came from.
        let url = BriefingExport.keep(source)
        let title = Self.title(of: url.path, fallback: session.title ?? session.project)
        let project = session.bot?.name ?? Projects.shared.look(session.root, fallbackName: session.project).name
        recent.removeAll { $0.path == url.path }
        recent.insert(Recent(path: url.path, title: title, date: Date(), project: project, root: session.root), at: 0)
        recent = Array(recent.prefix(300))
        saveRecent()
        // One briefing at a time: a new one waits until the one playing is done (it's in the list already).
        if Reader.shared.isBriefing { waiting = url } else { open(url) }
    }

    /// A briefing that came in while another one played.
    private var waiting: URL?

    private func openWaiting() {
        guard let next = waiting else { return }
        waiting = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.open(next) }
    }

    private func saveRecent() {
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: "recentBriefings") }
    }

    // MARK: Share

    /// Opens the briefing (if it isn't already) and builds its copy with the voice inside.
    func share(_ path: String, as kind: ShareKind = .page) {
        let url = URL(fileURLWithPath: path)
        if self.url?.standardizedFileURL == url.standardizedFileURL, web?.isLoading == false {
            shareCurrent(as: kind)
        } else {
            shareWhenLoaded = kind
            open(url)
        }
    }

    /// The copy with the voice (a page that plays in a browser), or a video for the phone.
    func shareCurrent(as kind: ShareKind = .page) {
        guard !sharing, let url, let web else { return }
        sharing = true
        let split = "JSON.stringify([...document.querySelectorAll('section.step')].map(s => { const t = s.dataset.say || ''; "
            + "return t.match(/[^.!?…]+[.!?…]+[\"»”)]?\\s*|[^.!?…]+$/g) || [t]; }))"
        web.evaluateJavaScript(split) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let sentences = (result as? String)
                    .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[String]] }?
                    .map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } } ?? []
                guard !sentences.joined().isEmpty else { return self.shareFinished(nil, error: "Die Seite hat keinen Text zum Vorlesen.") }
                self.shareStatus = "Ton wird erstellt …"
                Task { @MainActor in
                    do {
                        let file = kind == .video
                            ? try await BriefingVideo.make(url, sentences: sentences) { [weak self] status in self?.shareStatus = status }
                            : try await BriefingExport.withVoice(url, sentences: sentences) { [weak self] fraction in
                                self?.shareStatus = "Ton wird erstellt … \(Int(fraction * 100)) %"
                            }
                        self.shareFinished(file, error: nil)
                    } catch {
                        self.shareFinished(nil, error: SpeechError.short(error))
                    }
                }
            }
        }
    }

    private func shareFinished(_ file: URL?, error: String?) {
        sharing = false
        guard let file else {
            shareStatus = "Teilen ging nicht" + (error.map { ": " + $0 } ?? "")
            return
        }
        shareStatus = nil
        // The Finder shows the copy; the island makes room for it.
        Island.shared.closeBig()
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    /// Shows the page's file in the Finder.
    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Opens the page in the default browser (without Yap's voice).
    func openInBrowser(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Opens a briefing page (again) in the big island, ready to play.
    func open(_ url: URL) {
        Island.shared.open(.briefings)
        load(url)
    }

    /// Shows a page in the island without opening it (the newest, when the list opens).
    func load(_ url: URL) {
        guard url.standardizedFileURL != self.url?.standardizedFileURL else { return }
        if Reader.shared.isBriefing { Reader.shared.dismiss() }
        self.url = url
        title = recent.first { $0.path == url.path }?.title
        shareStatus = nil
        sentState = ""   // a new page starts idle
        steps = []
        step = -1
        sentence = -1
        let web = self.web ?? makeWebView()
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    /// Plays the open page from `step` (or on, when paused).
    func play(from step: Int? = nil) {
        let reader = Reader.shared
        if reader.isBriefing, reader.isPaused, step == nil || step == self.step {
            reader.togglePause()
        } else if !steps.isEmpty {
            self.step = -1
            self.sentence = -1
            reader.brief(steps, from: step ?? 0, session: session)
        }
    }

    /// The voice reached sentence `sentence` of step `step`.
    func go(_ step: Int, sentence: Int) {
        guard step != self.step || sentence != self.sentence else { return }
        self.step = step
        self.sentence = sentence
        web?.evaluateJavaScript("window.yapGo && window.yapGo(\(step), \(sentence))")
    }

    func finished() {
        step = -1
        sentence = -1
        send(state: "done")
        openWaiting()
    }

    /// The reader is "loading" for a moment at every chunk, even with its audio ready: telling the page
    /// each time restarts the dot's animation, a faint flicker. Only a real wait shows, and only changes go out.
    private var sentState = ""
    private var pendingLoading: DispatchWorkItem?

    private func update(state: String) {
        pendingLoading?.cancel()
        pendingLoading = nil
        if state == "loading" {
            let work = DispatchWorkItem { [weak self] in self?.sendOnce("loading") }
            pendingLoading = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        } else {
            sendOnce(state)
        }
    }

    private func sendOnce(_ state: String) {
        guard state != sentState else { return }
        send(state: state)
    }

    private func send(state: String) {
        sentState = state
        web?.evaluateJavaScript("window.yapState && window.yapState('\(state)')")
    }

    // MARK: Page → Yap

    /// The page's controls: play (from a step), pause.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        let reader = Reader.shared
        switch action {
        case "play":
            play(from: body["step"] as? Int)
        case "pause":
            if reader.isBriefing, !reader.isPaused { reader.togglePause() }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // The page's own title names it in the island and in the list.
        if let title = webView.title, !title.isEmpty, let path = url?.path {
            self.title = title
            if let index = recent.firstIndex(where: { $0.path == path }), recent[index].title != title {
                recent[index].title = title
                saveRecent()
            }
        }
        if let kind = shareWhenLoaded {
            shareWhenLoaded = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.shareCurrent(as: kind) }
        }
        webView.evaluateJavaScript("document.body.classList.add('window', 'yap'); JSON.stringify(window.yapSteps ? window.yapSteps() : [])") { [weak self] result, _ in
            MainActor.assumeIsolated {
                self?.steps = (result as? String)
                    .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }?
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
            }
        }
    }

    /// Links open in the browser, not in the briefing.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, let url = action.request.url {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    // MARK: Page

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(WeakHandler(self), name: "yap")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 600), configuration: configuration)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        self.web = web
        return web
    }
}

/// WKUserContentController keeps its handlers; this keeps it from keeping Briefing.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
