import AppKit
import Combine
import WebKit

/// A narrated briefing (the yap-briefing skill): an HTML page with steps,
/// each carrying what the voice says while it is shown. Yap opens it in a
/// window of its own and waits; when you press play on the page, Yap reads
/// the steps and the page follows the voice, with Yap's dot pointing at what
/// each sentence is about. Pause, jump to a step, play again whenever you like.
@MainActor
final class Briefing: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate {
    static let shared = Briefing()

    struct Recent: Codable, Identifiable, Equatable {
        var path: String
        var title: String
        var date: Date
        var id: String { path }
    }

    /// The last briefings, newest first, to open again from the menu.
    @Published private(set) var recent: [Recent] = []

    private var window: NSWindow?
    private var web: WKWebView?
    private var url: URL?
    private var steps: [String] = []
    private var session: Session?
    private var step = -1
    private var sentence = -1
    private var subscriptions: Set<AnyCancellable> = []

    private override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "recentBriefings"),
           let list = try? JSONDecoder().decode([Recent].self, from: data) {
            recent = list.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        // The page shows whether Yap is speaking, paused or done.
        let reader = Reader.shared
        Publishers.CombineLatest3(reader.$isActive, reader.$isPaused, reader.$isLoading)
            .combineLatest(reader.$current.map { $0?.kind == .briefing })
            .sink { [weak self] state, briefing in
                let (active, paused, loading) = state
                self?.send(state: briefing && active ? (paused ? "paused" : loading ? "loading" : "speaking") : "idle")
            }
            .store(in: &subscriptions)
    }

    /// A new briefing from a session: open it, ready to play.
    func present(_ url: URL, session: Session) {
        self.session = session
        let title = session.title ?? session.project
        recent.removeAll { $0.path == url.path }
        recent.insert(Recent(path: url.path, title: title, date: Date()), at: 0)
        recent = Array(recent.prefix(30))
        saveRecent()
        open(url)
    }

    private func saveRecent() {
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: "recentBriefings") }
    }

    /// Shows the page's file in the Finder.
    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Opens the page in the default browser (without Yap's voice).
    func openInBrowser(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Opens a briefing page (again).
    func open(_ url: URL) {
        if Reader.shared.isBriefing { Reader.shared.stop() }
        self.url = url
        steps = []
        step = -1
        sentence = -1
        let web = self.web ?? makeWindow()
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        Island.shared.menuOpen = false
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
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
    }

    private func send(state: String) {
        web?.evaluateJavaScript("window.yapState && window.yapState('\(state)')")
    }

    // MARK: Page → Yap

    /// The page's controls: play (from a step), pause.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        let reader = Reader.shared
        switch action {
        case "play":
            let from = body["step"] as? Int
            if reader.isBriefing, reader.isPaused, from == nil || from == step {
                reader.togglePause()
            } else if !steps.isEmpty {
                step = -1
                reader.brief(steps, from: from ?? 0, session: session)
            }
        case "pause":
            if reader.isBriefing, !reader.isPaused { reader.togglePause() }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // The page's own title names the window and the entry in the menu.
        if let title = webView.title, !title.isEmpty, let path = url?.path {
            window?.title = title
            window?.representedURL = url
            if let index = recent.firstIndex(where: { $0.path == path }), recent[index].title != title {
                recent[index].title = title
                saveRecent()
            }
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

    // MARK: Window

    /// Closing the window ends its reading.
    func windowWillClose(_ notification: Notification) {
        if Reader.shared.isBriefing { Reader.shared.stop() }
    }

    private func makeWindow() -> WKWebView {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: min(1040, screen.width - 80), height: min(780, screen.height - 80))
        let window = NSWindow(contentRect: CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2,
                                                  width: size.width, height: size.height),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        // A real title bar: a web view under a transparent one takes the clicks, so the window can't be dragged.
        window.title = "Briefing"
        window.minSize = CGSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.05, alpha: 1)
        window.delegate = self
        window.setFrameAutosaveName("YapBriefing")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(WeakHandler(self), name: "yap")
        let web = WKWebView(frame: window.contentView!.bounds, configuration: configuration)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        window.contentView?.addSubview(web)
        self.window = window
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
