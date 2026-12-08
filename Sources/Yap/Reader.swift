import AppKit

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
    @Published private(set) var progress = 0.0
    @Published private(set) var message: String?
    @Published private(set) var speed = Settings.shared.speed
    /// Readings waiting their turn: summaries in order, at most a few step messages.
    @Published private(set) var queue: [Reading] = []

    private var chunks: [Chunk] = []
    private var index = 0
    private var sentenceIndex = -1
    private var clips: [Int: Task<SpeechClip, Error>] = [:]
    private var engine: SpeechEngine?
    private var player: ClipPlayer?
    private var clip: SpeechClip?
    private var timer: Timer?
    private var generation = 0

    private var lookahead: Int { engine?.isRemote == true ? 3 : 2 }

    // MARK: Entry points

    /// An agent's summary at the end of a reply. Step messages still waiting
    /// are dropped: the summary covers them.
    func announce(_ text: String, session: Session, items: [UUID], closed: [UUID]) {
        queue.removeAll { if case .along = $0.kind { true } else { false } }
        let reading = Reading(kind: .summary, text: text, session: session, items: items, closed: closed)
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
        if isActive {
            queue.append(reading)
        } else {
            start(reading)
        }
    }

    private func next() {
        guard !queue.isEmpty else { return }
        start(queue.removeFirst())
    }

    // MARK: Session

    /// - Parameter offset: where in the text to begin (a briefing's step).
    private func start(_ reading: Reading, from offset: Int = 0) {
        halt()
        current = reading
        let isSummary = reading.kind == .summary
        let engine = Settings.shared.makeEngine(rewrite: reading.kind == .selection, bot: reading.session?.bot?.name)
        let cleanup = true
        let chunks = engine.isRemote
            ? Chunker.chunks(from: reading.text, cleanup: cleanup, firstLimit: 320, limit: 650)
            : Chunker.chunks(from: reading.text, cleanup: cleanup)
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
        clips.values.forEach { $0.cancel() }
        clips = [:]
        player?.stop()
        player = nil
        clip = nil
        timer?.invalidate()
        timer = nil
        chunks = []
        isActive = false
        isFinished = false
        isPaused = false
        isLoading = false
        wordRange = nil
        sentenceRange = nil
        progress = 0
        HighlightOverlay.shared.end()
    }

    /// Esc or ✕: stops and closes; what was waiting goes too.
    func stop() {
        halt()
        queue.removeAll()
        current = nil
        Items.shared.saveDrafts()
        Island.shared.hideReading()
        ClipFiles.clear()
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
        sentenceIndex = -1
        progress = 1
        HighlightOverlay.shared.end()
        isActive = false
        if reading?.kind == .briefing { Briefing.shared.finished() }
        if !queue.isEmpty { return next() }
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

    /// Developer aid: shows a reading mid-sentence without playing it (see `Yap snapshot`).
    func preview(_ reading: Reading, sentence: NSRange, word: NSRange, progress: Double) {
        current = reading
        chunkText = reading.text
        sentenceRange = sentence
        wordRange = word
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
        speed = min(max(value, ClipPlayer.speedRange.lowerBound), ClipPlayer.speedRange.upperBound)
        player?.rate = Float(speed)
        Settings.shared.speed = speed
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
        progress = Double(i) / Double(chunks.count)
        sentenceIndex = -1
        show(sentence: sentence)
        isLoading = true

        for j in i...min(i + lookahead, chunks.count - 1) { _ = clipTask(j) }
        for old in clips.keys where old < i - 1 { clips.removeValue(forKey: old) }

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
        clips.values.forEach { $0.cancel() }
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
        if wordRange != mark.range { wordRange = mark.range }
        show(sentence: chunks[index].sentenceIndex(at: mark.range.location))
    }

    private func show(sentence: Int) {
        guard sentence != sentenceIndex, chunks.indices.contains(index),
              chunks[index].sentences.indices.contains(sentence) else { return }
        sentenceIndex = sentence
        let s = chunks[index].sentences[sentence]
        sentenceRange = s.spoken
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
        show(sentence: sentence)
    }

    private func startTime(ofSentence sentence: Int) -> TimeInterval {
        guard let clip, chunks[index].sentences.indices.contains(sentence) else { return 0 }
        let offset = chunks[index].sentences[sentence].spoken.location
        if let mark = clip.marks.first(where: { $0.range.location >= offset }) { return mark.time }
        return clip.duration * Double(offset) / Double(max((chunkText as NSString).length, 1))
    }
}
