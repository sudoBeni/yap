import FluidAudio
import Foundation

// MARK: - Kokoro (offline, English)

/// Kokoro-82M on the Neural Engine (through FluidAudio): a natural offline voice,
/// but English only. It speaks the English chunks; every other chunk, and every
/// chunk while the model is still downloading, goes to the Apple voice.
final class KokoroEngine: SpeechEngine {
    let name = "Kokoro"
    let isRemote = false
    private let voice: String
    private let fallback: AppleEngine
    private let rewriter: AppleEngine.Rewriter?

    init(voice: String, fallback: AppleEngine, rewriter: AppleEngine.Rewriter?) {
        self.voice = voice
        self.fallback = fallback
        self.rewriter = rewriter
    }

    func synthesize(_ chunk: Chunk) async throws -> SpeechClip {
        guard chunk.language == "en", let kokoro = await Kokoro.shared.manager() else {
            return try await fallback.synthesize(chunk)
        }
        var script: ScriptWriter.Script?
        if let rewriter {
            script = await ScriptWriter.rewrite(chunk, baseURL: rewriter.baseURL, apiKey: rewriter.apiKey,
                                                model: rewriter.model)
        }
        let wav: Data
        do {
            wav = try await kokoro.synthesize(text: script?.text ?? chunk.text, voice: voice)
        } catch {
            return try await fallback.synthesize(chunk)
        }
        Kokoro.shared.used()
        let url = ClipFiles.newURL("wav")
        try wav.write(to: url)
        // 24 kHz mono 16-bit PCM after a 44-byte header.
        let duration = Double(max(wav.count - 44, 0)) / 2 / 24_000
        let marks = script?.segments.map { CloudEngine.mappedMarks(chunk, spokenSegments: $0, duration: duration) }
            ?? CloudEngine.estimatedMarks(chunk.text, duration: duration)
        return SpeechClip(url: url, duration: duration, marks: marks)
    }
}

/// The one Kokoro model Yap keeps: downloaded once (on first use, in the background),
/// loaded when English is read, let go after a few quiet minutes to give back its memory.
final class Kokoro: ObservableObject, @unchecked Sendable {
    static let shared = Kokoro()

    enum State: Equatable {
        case absent, downloading, ready, failed(String)
    }

    /// The English voices (American and British).
    static let voices = KokoroAneConstants.englishVoices.filter { ["af_", "am_", "bf_", "bm_"].contains(String($0.prefix(3))) }
    static let defaultVoice = "af_heart"

    @MainActor @Published private(set) var state: State = .absent
    private let lock = NSLock()
    private var loaded: KokoroAneManager?
    private var loading: Task<KokoroAneManager?, Never>?
    private var idle: Task<Void, Never>?
    private static let downloadedKey = "kokoroDownloaded"

    private init() {
        let downloaded = UserDefaults.standard.bool(forKey: Self.downloadedKey)
        Task { @MainActor in if downloaded, self.state == .absent { self.state = .ready } }
    }

    /// The loaded model. Once downloaded it loads in about a second, so this waits;
    /// before that it starts the download and returns nil, and the Apple voice speaks.
    func manager() async -> KokoroAneManager? {
        let (task, downloaded) = startLoading()
        return downloaded ? await task.value : nil
    }

    /// Starts the download ahead of the first English text (from the settings).
    func prepare() { _ = startLoading() }

    private func startLoading() -> (Task<KokoroAneManager?, Never>, Bool) {
        lock.lock()
        defer { lock.unlock() }
        let downloaded = UserDefaults.standard.bool(forKey: Self.downloadedKey)
        if let loaded { return (Task { loaded }, true) }
        if let loading { return (loading, downloaded) }
        if !downloaded { Task { @MainActor in self.state = .downloading } }
        let task = Task<KokoroAneManager?, Never> {
            let manager = KokoroAneManager(version: .v3)
            do {
                try await manager.initialize(prewarm: .stages)
                self.finishLoading(manager)
                return manager
            } catch {
                self.finishLoading(nil)
                let message = error.localizedDescription
                Task { @MainActor in self.state = .failed(message) }
                return nil
            }
        }
        loading = task
        return (task, downloaded)
    }

    private func finishLoading(_ manager: KokoroAneManager?) {
        lock.lock()
        loaded = manager
        loading = nil
        lock.unlock()
        guard manager != nil else { return }
        UserDefaults.standard.set(true, forKey: Self.downloadedKey)
        Task { @MainActor in self.state = .ready }
        used()
    }

    /// Restarts the countdown after which the model leaves memory.
    func used() {
        lock.lock()
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            self?.unload()
        }
        lock.unlock()
    }

    private func unload() {
        lock.lock()
        let manager = loaded
        loaded = nil
        lock.unlock()
        Task { await manager?.cleanup() }
    }
}
