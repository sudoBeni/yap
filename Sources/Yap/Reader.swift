import AppKit
import Combine

/// Reads text aloud: splits it into chunks, synthesizes a few ahead while the
/// current one plays, and keeps the island in sync with the audio, word by word.
///
/// Three kinds of text: an agent's summary (with its open items), what the
/// agent writes along the way (reading along), and text you marked.
@MainActor
final class Reader: ObservableObject {
    static let shared = Reader()

    enum Kind: Equatable {
        case summary
        case along(thinking: Bool)
        case selection
        /// A briefing page, played when you press play on it.
        case briefing
    }

    struct Reading {
        var kind: Kind
        var text: String
        var session: Session?
        var items: [UUID] = []
        var closed: [UUID] = []
        var locator: TextLocator?
        /// For a briefing: where each step's text starts in `text`; the page follows the voice.
        var stepStarts: [Int]?
        /// "Aus <project>." is already in front of the text.
        var introduced = false
        /// How long that is: the preview shows the text after it.
        var introLength = 0
        /// A summary's entry in the history; read to the end, it counts as heard.
        var historyID: UUID?
        /// Pictures and tables to show while parts of it are spoken; ranges in the text without the intro.
        var visuals: [Visual] = []
        /// The whole reply, and what it holds (files, texts, tables), to look at without the chat.
        var body: String?
        var attachments: [Attachment] = []

        /// The project it comes from (a bot counts as its own): readings are kept apart by it.
        var project: String? { session.map { $0.bot?.folder ?? $0.root } }
        var projectName: String? { session.map { $0.bot?.name ?? Projects.shared.look($0.root, fallbackName: $0.project).name } }
    }

    /// Readings waiting in the inbox, by project, oldest project first.
    struct Waiting: Identifiable {
        let id: String
        let name: String
        let session: Session?
        let readings: [Reading]
    }

    @Published private(set) var current: Reading?
    @Published private(set) var isActive = false
    /// A summary was read to the end; it stays, so its items can be answered and it can be heard again.
    @Published private(set) var isFinished = false
    @Published private(set) var isPaused = false
    @Published private(set) var isLoading = false
    @Published private(set) var chunkText = ""
    @Published private(set) var wordRange: NSRange?
    @Published private(set) var sentenceRange: NSRange?
    /// The reading's text in blocks (lists, tables …), for the preview.
    @Published private(set) var markup: Markup?
    /// Where the spoken sentence (a table row, a list item) and word sit in the reading's text.
    @Published private(set) var sourceRange: NSRange?
    /// What the sentence being spoken shows, if anything: a picture or table, big above the text.
    var visual: Visual? {
        guard let reading = current, !reading.visuals.isEmpty, isActive, let source = sourceRange else { return nil }
        let at = source.location - reading.introLength
        return reading.visuals.first { NSLocationInRange(at, $0.range) }
    }
    private var shownVisual: String?
    @Published private(set) var sourceWord: NSRange?
    /// The spoken sentence is the text as written, so a word maps one to one.
    private var sourceMatches = false
    @Published private(set) var progress = 0.0
    @Published private(set) var message: String?
    /// The tempo, as the settings have it (the keys, the island and the settings window all change that).
    @Published private(set) var speed = Settings.shared.speed
    /// Readings waiting their turn: summaries in order, at most a few step messages.
    @Published private(set) var queue: [Reading] = []
    /// Summaries from other projects that came in while one was being read. They wait here, by project,
    /// until you click them (or, with the setting, until the reading ends): one project at a time.
    @Published private(set) var inbox: [Reading] = []
    /// The project heard last; a reading from another one starts with its name.
    private var lastProject: String?

    var waiting: [Waiting] {
        var order: [String] = []
        var groups: [String: [Reading]] = [:]
        for reading in inbox {
            let key = reading.project ?? ""
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(reading)
        }
        return order.map { key in
            let readings = groups[key]!
            return Waiting(id: key, name: readings[0].projectName ?? "Yap", session: readings.last?.session, readings: readings)
        }
    }

    private var chunks: [Chunk] = []
    private var index = 0
    private var sentenceIndex = -1
    private var clips: [Int: Task<SpeechClip, Error>] = [:]
    private var engine: SpeechEngine?
    private var player: ClipPlayer?
    private var clip: SpeechClip?
    private var timer: Timer?
    private var generation = 0
    private var speedSubscription: AnyCancellable?

    private var lookahead: Int { engine?.isRemote == true ? 3 : 2 }

    private init() {
        speedSubscription = Settings.shared.$speed.sink { [weak self] speed in
            self?.speed = speed
            self?.player?.rate = Float(speed)
        }
    }

    // MARK: Entry points

    /// An agent's summary at the end of a reply. Step messages still waiting
    /// are dropped: the summary covers them.
    func announce(_ text: String, session: Session, items: [UUID], closed: [UUID], history: UUID? = nil,
                  visuals: [Visual] = [], body: String? = nil) {
        queue.removeAll { if case .along = $0.kind, $0.session?.id == session.id { true } else { false } }
        let reading = Reading(kind: .summary, text: text, session: session, items: items, closed: closed, historyID: history,
                              visuals: visuals, body: body,
                              attachments: Attachment.of(body: body, spoken: text, bot: session.bot != nil, cwd: session.cwd))
        // The summary takes over from a step of the same session; another session's waits its turn.
        if case .along = current?.kind, isActive, current?.session?.id == session.id {
            return start(reading)
        }
        enqueue(reading)
    }

    /// A briefing page's steps, read one after the other from `step` on, the page moving along.
    /// You pressed play, so it starts right away.
    func brief(_ steps: [String], from step: Int, session: Session?) {
        var text = ""
        var starts: [Int] = []
        for step in steps {
            if !text.isEmpty { text += "\n\n" }
            starts.append((text as NSString).length)
            text += step
        }
        queue.removeAll { if case .along = $0.kind { true } else { false } }
        let reading = Reading(kind: .briefing, text: text, session: session, stepStarts: starts)
        interrupt(with: reading, from: starts.indices.contains(step) ? starts[step] : 0)
    }

    var isBriefing: Bool { current?.kind == .briefing && (isActive || isPaused) }

    /// What the agent writes between its steps; only the newest few wait, so you stay with it.
    func readAlong(_ text: String, session: Session, thinking: Bool = false) {
        let reading = Reading(kind: .along(thinking: thinking), text: text, session: session)
        // Another project is being read: its steps would only interrupt; its summary will come to the inbox.
        if isActive, let other = current?.project, reading.project != other { return }
        let waiting = queue.filter { if case .along = $0.kind { true } else { false } }
        if waiting.count >= 2, let oldest = queue.firstIndex(where: { if case .along = $0.kind { true } else { false } }) {
            queue.remove(at: oldest)
        }
        enqueue(reading)
    }

    /// Marked text: replaces whatever is being read.
    /// What was waiting (summaries of other sessions) comes after it.
    func read(selection text: String, locator: TextLocator?) {
        queue.removeAll { $0.kind == .selection }
        interrupt(with: Reading(kind: .selection, text: text, locator: locator))
    }

    /// Something you asked for (marked text, play on a briefing) goes first. A summary it cuts
    /// short isn't lost: it is read again, from the start, right after.
    private func interrupt(with reading: Reading, from offset: Int = 0) {
        if let current, current.kind == .summary, isActive, !isFinished {
            queue.insert(current, at: 0)
        }
        start(reading, from: offset)
    }

    private func enqueue(_ reading: Reading) {
        guard isActive else { return start(reading) }
        // From another project: to the inbox, with a soft sound, instead of talking over this one.
        if reading.kind == .summary, let project = reading.project, let other = current?.project, project != other {
            inbox.append(reading)
            NSSound(named: "Pop")?.play()
            return
        }
        queue.append(reading)
    }

    /// A click on a project in the inbox: its readings now, one after the other. What was being read
    /// goes back to the inbox (from the start), so projects never mix.
    func hear(_ project: String) {
        let picked = inbox.filter { ($0.project ?? "") == project }
        inbox.removeAll { ($0.project ?? "") == project }
        play(picked)
    }

    /// Everything of a project you haven't heard yet (also what came while Yap was muted,
    /// stopped or closed), oldest first.
    func hearUnheard(root: String) {
        let live = inbox.filter { $0.session?.root == root }
        inbox.removeAll { $0.session?.root == root }
        var readings: [Reading] = []
        for entry in History.shared.unheard(root: root) {
            readings.append(live.first { $0.historyID == entry.id } ?? reading(entry))
        }
        readings += live.filter { $0.historyID == nil }
        play(readings)
    }

    /// Everything not heard yet, from all projects: one project after the other, the one waiting longest first.
    func hearAllUnheard() {
        let roots = History.shared.entries.filter { !$0.heard }.map(\.root)
        var seen = Set<String>()
        var readings: [Reading] = []
        for root in roots where seen.insert(root).inserted {
            let live = inbox.filter { $0.session?.root == root }
            inbox.removeAll { $0.session?.root == root }
            for entry in History.shared.unheard(root: root) {
                readings.append(live.first { $0.historyID == entry.id } ?? reading(entry))
            }
            readings += live.filter { $0.historyID == nil }
        }
        let rest = inbox
        inbox.removeAll()
        play(readings + rest)
    }

    /// One summary from the history, heard again.
    func hear(entry: History.Entry) {
        let live = inbox.first { $0.historyID == entry.id }
        inbox.removeAll { $0.historyID == entry.id }
        play([live ?? reading(entry)])
    }

    private func reading(_ entry: History.Entry) -> Reading {
        let session = History.shared.session(entry)
        return Reading(kind: .summary, text: entry.text, session: session, historyID: entry.id,
                       visuals: entry.visuals ?? [], body: entry.body,
                       attachments: Attachment.of(body: entry.body, spoken: entry.text, bot: session.bot != nil, cwd: entry.cwd))
    }

    /// Readings you picked, now, one after the other. What was being read goes back to the
    /// inbox (from the start), so projects never mix.
    private func play(_ picked: [Reading]) {
        guard let first = picked.first else { return }
        if let current, isActive, !isFinished, current.kind == .summary,
           !picked.contains(where: { $0.historyID != nil && $0.historyID == current.historyID }) {
            inbox.insert(current, at: 0)
        }
        // Steps go; so does a picked summary that was already waiting its turn, or it would come twice.
        let ids = Set(picked.compactMap(\.historyID))
        queue.removeAll { reading in
            if case .along = reading.kind { return true }
            return reading.historyID.map(ids.contains) ?? false
        }
        queue.insert(contentsOf: picked.dropFirst(), at: 0)
        start(first)
    }

    private func next() {
        guard !queue.isEmpty else { return }
        start(queue.removeFirst())
    }

    // MARK: Session

    /// - Parameter offset: where in the text to begin (a briefing's step).
    private func start(_ reading: Reading, from offset: Int = 0) {
        halt()
        var reading = reading
        // Coming from another project than the last one heard: say where from, first.
        if reading.kind == .summary || reading.kind == .along(thinking: false), let project = reading.project {
            if project != lastProject, !reading.introduced, let session = reading.session {
                let intro = session.bot.map { "\($0.name)." }
                    ?? "Aus \(Projects.shared.spokenName(session.root, fallbackName: session.project))."
                // On its own line, so a table or list that opens the text stays one (and is read with it).
                reading.text = intro + "\n" + reading.text
                reading.introduced = true
                reading.introLength = ((intro + "\n") as NSString).length
            }
            lastProject = project
        }
        current = reading
        shownVisual = nil
        markup = Markup(reading.text, from: reading.introLength)
        let isSummary = reading.kind == .summary
        let engine = Settings.shared.makeEngine(rewrite: reading.kind == .selection, bot: reading.session?.bot?.name)
        let chunks = engine.isRemote
            ? Chunker.chunks(from: reading.text, firstLimit: 320, limit: 650)
            : Chunker.chunks(from: reading.text)
        guard !chunks.isEmpty else {
            // Nothing to say, but items to show.
            if isSummary, !(reading.items.isEmpty && reading.closed.isEmpty) {
                isFinished = true
                Island.shared.showReading()
                foldWhenIdle(after: 6)
            } else {
                current = nil
                next()
            }
            return
        }
        self.chunks = chunks
        self.engine = engine
        message = nil
        isActive = true
        if reading.kind == .selection { HighlightOverlay.shared.begin() }
        Island.shared.showReading()
        play(chunks.lastIndex { ($0.sentences.first?.source.location ?? 0) <= offset } ?? 0)
    }

    /// Stops the audio and forgets the reading, without touching the queue.
    private func halt() {
        generation += 1
        player?.stop()
        discard(Array(clips.values))
        clips = [:]
        player = nil
        clip = nil
        timer?.invalidate()
        timer = nil
        chunks = []
        chunkText = ""
        isActive = false
        isFinished = false
        isPaused = false
        isLoading = false
        wordRange = nil
        sentenceRange = nil
        sourceRange = nil
        sourceWord = nil
        progress = 0
        HighlightOverlay.shared.end()
    }

    /// Clips nobody will play anymore: their audio files go, also of ones still being made.
    private func discard(_ tasks: [Task<SpeechClip, Error>]) {
        for task in tasks {
            task.cancel()
            Task.detached { if let clip = try? await task.value { try? FileManager.default.removeItem(at: clip.url) } }
        }
    }

    /// Esc or ✕: stops and closes; what was waiting goes too.
    func stop() {
        halt()
        queue.removeAll()
        inbox.removeAll()
        current = nil
        Items.shared.saveDrafts()
        Island.shared.hideReading()
    }

    /// Closes a finished summary and goes on with the next reading.
    func dismiss() {
        halt()
        current = nil
        Items.shared.saveDrafts()
        if queue.isEmpty { Island.shared.hideReading() } else { next() }
    }

    private func finish() {
        let reading = current
        generation += 1
        player?.stop()
        player = nil
        clip = nil
        timer?.invalidate()
        timer = nil
        isPaused = false
        isLoading = false
        wordRange = nil
        sentenceRange = nil
        sourceRange = nil
        sourceWord = nil
        sentenceIndex = -1
        progress = 1
        HighlightOverlay.shared.end()
        isActive = false
        if reading?.kind == .briefing { Briefing.shared.finished() }
        if reading?.kind == .summary, let id = reading?.historyID { History.shared.markHeard(id) }
        if !queue.isEmpty { return next() }
        if Settings.shared.continueProjects, let project = inbox.first?.project { return hear(project) }
        guard reading?.kind == .summary else {
            current = nil
            return Island.shared.hideReading()
        }
        // A summary stays for a moment, then folds into the notch; its items wait in the menu.
        isFinished = true
        foldWhenIdle(after: 4)
    }

    private func foldWhenIdle(after delay: TimeInterval) {
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == token, self.isFinished else { return }
            if Island.shared.isBusy { return self.foldWhenIdle(after: 1.5) }
            self.dismiss()
        }
    }

    /// Hears the finished summary again.
    func replay() {
        guard isFinished, !chunks.isEmpty else { return }
        isFinished = false
        isActive = true
        generation += 1
        play(0)
    }

    func notify(_ text: String) {
        message = text
        Island.shared.showReading()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.message == text else { return }
            self.message = nil
            if !self.isActive && !self.isFinished && self.current == nil { Island.shared.hideReading() }
        }
    }

    /// Developer aid: readings waiting in the inbox (see `Yap snapshot`).
    func previewInbox(_ readings: [Reading]) { inbox = readings }

    /// Developer aid: shows a reading mid-sentence without playing it (see `Yap snapshot`).
    func preview(_ reading: Reading, sentence: NSRange, word: NSRange, progress: Double) {
        current = reading
        markup = Markup(reading.text, from: reading.introLength)
        chunkText = reading.text
        sentenceRange = sentence
        wordRange = word
        sourceRange = sentence
        sourceWord = word
        self.progress = progress
        isActive = true
    }

    // MARK: Controls

    func togglePause() {
        if isFinished { return replay() }
        guard isActive else { return }
        isPaused.toggle()
        if isPaused { player?.pause() } else { player?.play() }
    }

    func changeSpeed(by delta: Double) {
        let step = (speed > 2 || (speed == 2 && delta > 0)) ? 0.25 : 0.1
        let next = speed + (delta > 0 ? step : -step)
        let value = next > 2 ? (next * 4).rounded() / 4 : (next * 10).rounded() / 10
        Settings.shared.speed = min(max(value, ClipPlayer.speedRange.lowerBound), ClipPlayer.speedRange.upperBound)
    }

    func nextSentence() {
        guard isActive else { return }
        if player != nil, sentenceIndex + 1 < chunks[index].sentences.count {
            seek(toSentence: sentenceIndex + 1)
        } else if index + 1 < chunks.count {
            play(index + 1)
        } else {
            finish()
        }
    }

    func previousSentence() {
        guard isActive else { return }
        guard let player else {
            if index > 0 { play(index - 1) }
            return
        }
        let current = max(sentenceIndex, 0)
        if player.currentTime - startTime(ofSentence: current) > 1.5 {
            seek(toSentence: current)
        } else if current > 0 {
            seek(toSentence: current - 1)
        } else if index > 0 {
            play(index - 1, sentence: chunks[index - 1].sentences.count - 1)
        } else {
            seek(toSentence: 0)
        }
    }

    /// Skips the rest of this reading and goes on with the next one.
    func skip() {
        guard isActive else { return }
        finish()
    }

    // MARK: Playback

    private func play(_ i: Int, sentence: Int = 0) {
        player?.stop()
        player = nil
        clip = nil
        timer?.invalidate()

        index = i
        chunkText = chunks[i].text
        wordRange = nil
        sourceWord = nil
        progress = Double(i) / Double(chunks.count)
        sentenceIndex = -1
        show(sentence: sentence)
        isLoading = true

        for j in i...min(i + lookahead, chunks.count - 1) { _ = clipTask(j) }
        // Only the chunk before stays (for "previous sentence"); a clip let go is made again when needed.
        discard(clips.keys.filter { $0 < i - 1 }.compactMap { clips.removeValue(forKey: $0) })

        let generation = self.generation
        // AI voices wait for two chunks up front, so the reading doesn't stall after the first.
        let headStart = i == 0 && engine?.isRemote == true && chunks.count > 1
        Task {
            do {
                let clip = try await clipTask(i).value
                if headStart { _ = try? await clipTask(1).value }
                guard generation == self.generation, index == i else { return }
                begin(clip, sentence: sentence)
            } catch {
                guard generation == self.generation, index == i, !(error is CancellationError) else { return }
                fail(error, at: i)
            }
        }
    }

    private func clipTask(_ i: Int) -> Task<SpeechClip, Error> {
        if let task = clips[i] { return task }
        let engine = self.engine!
        let chunk = chunks[i]
        let task = Task { try await engine.synthesize(chunk) }
        clips[i] = task
        return task
    }

    /// The AI voice failed: say why and go on with the Apple voice.
    private func fail(_ error: Error, at i: Int) {
        if engine is AppleEngine {
            halt()
            current = nil
            return notify("Vorlesen ging nicht: \(error.localizedDescription)")
        }
        message = "KI-Stimme ging nicht (\(SpeechError.short(error))). Weiter mit der Apple-Stimme."
        discard(Array(clips.values))
        clips = [:]
        engine = Settings.shared.makeFallbackEngine(bot: current?.session?.bot?.name)
        play(i, sentence: max(sentenceIndex, 0))
    }

    private func begin(_ clip: SpeechClip, sentence: Int) {
        isLoading = false
        do {
            let player = try ClipPlayer(url: clip.url)
            player.rate = Float(speed)
            player.onFinish = { [weak self, weak player] in
                guard let self, let player, player === self.player else { return }
                if self.index + 1 < self.chunks.count { self.play(self.index + 1) } else { self.finish() }
            }
            self.player = player
            self.clip = clip
            if sentence > 0 { player.currentTime = startTime(ofSentence: sentence) }
            if !isPaused { player.play() }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } catch {
            fail(error, at: index)
        }
    }

    private func tick() {
        guard let player, let clip else { return }
        let time = player.currentTime
        let fraction = clip.duration > 0 ? min(max(time / clip.duration, 0), 1) : 0
        progress = (Double(index) + fraction) / Double(max(chunks.count, 1))
        guard let mark = clip.marks.last(where: { $0.time <= time + 0.03 }) else { return }
        show(sentence: chunks[index].sentenceIndex(at: mark.range.location))
        if wordRange != mark.range {
            wordRange = mark.range
            let s = chunks[index].sentences[max(sentenceIndex, 0)]
            sourceWord = sourceMatches && NSLocationInRange(mark.range.location, s.spoken)
                ? NSRange(location: s.source.location + mark.range.location - s.spoken.location, length: mark.range.length) : nil
        }
    }

    private func show(sentence: Int) {
        guard sentence != sentenceIndex, chunks.indices.contains(index),
              chunks[index].sentences.indices.contains(sentence) else { return }
        sentenceIndex = sentence
        let s = chunks[index].sentences[sentence]
        sentenceRange = s.spoken
        sourceRange = s.source
        if let visual, visual.id != shownVisual {
            // Something to look at: folded away, the island opens to show it
            // (in focus mode it shows under the word, the island stays as it is).
            shownVisual = visual.id
            if !Settings.shared.focusMode && !Island.shared.expanded && !Island.shared.isBig { Island.shared.toggleExpanded() }
        }
        if let text = current?.text as NSString?, NSMaxRange(s.source) <= text.length,
           NSMaxRange(s.spoken) <= (chunkText as NSString).length {
            sourceMatches = text.substring(with: s.source) == (chunkText as NSString).substring(with: s.spoken)
        } else {
            sourceMatches = false
        }
        if let starts = current?.stepStarts, let step = starts.lastIndex(where: { $0 <= s.source.location }) {
            // Which sentence of its step this is, so the page can point at what it is about.
            let end = step + 1 < starts.count ? starts[step + 1] : Int.max
            let ordinal = chunks.flatMap(\.sentences).filter { $0.source.location >= starts[step] && $0.source.location < end
                && $0.source.location < s.source.location }.count
            Briefing.shared.go(step, sentence: ordinal)
        }
        HighlightOverlay.shared.highlight(current?.locator?.rects(for: s.source) ?? [])
    }

    private func seek(toSentence sentence: Int) {
        guard let player else { return }
        player.currentTime = startTime(ofSentence: sentence)
        wordRange = nil
        sourceWord = nil
        show(sentence: sentence)
    }

    private func startTime(ofSentence sentence: Int) -> TimeInterval {
        guard let clip, chunks[index].sentences.indices.contains(sentence) else { return 0 }
        let offset = chunks[index].sentences[sentence].spoken.location
        if let mark = clip.marks.first(where: { $0.range.location >= offset }) { return mark.time }
        return clip.duration * Double(offset) / Double(max((chunkText as NSString).length, 1))
    }
}
