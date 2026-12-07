import AVFoundation

/// When a word starts in the audio, and where it sits in `Chunk.text`.
struct WordMark {
    let time: TimeInterval
    let range: NSRange
}

/// Synthesized audio for one chunk.
struct SpeechClip {
    let url: URL
    let duration: TimeInterval
    var marks: [WordMark]
}

protocol SpeechEngine: AnyObject {
    var name: String { get }
    /// Synthesis takes seconds (network); worth bigger chunks and a head start.
    var isRemote: Bool { get }
    func synthesize(_ chunk: Chunk) async throws -> SpeechClip
}

enum SpeechError: LocalizedError {
    case missingKey
    case badBaseURL
    case server(Int, String)
    case noAudio

    var errorDescription: String? {
        switch self {
        case .missingKey: "Kein OpenRouter-Key. Trag ihn in den Einstellungen ein."
        case .badBaseURL: "Die Basis-URL der KI-Stimme ist keine gültige URL."
        case .server(let code, let message): "Fehler \(code): \(message)"
        case .noAudio: "Die Stimme hat kein Audio geliefert."
        }
    }

    /// A few words for the notice in the island.
    static func short(_ error: Error) -> String {
        switch error {
        case SpeechError.missingKey: "kein API-Key"
        case SpeechError.server(401, _), SpeechError.server(403, _): "API-Key ungültig"
        case SpeechError.server(402, _): "kein Guthaben"
        case SpeechError.server(let code, let message): "Fehler \(code): \(message.prefix(80))"
        case let error as URLError where error.code == .notConnectedToInternet: "keine Internetverbindung"
        default: error.localizedDescription
        }
    }
}

/// An endpoint under the API base URL from Settings, which may be mistyped.
func apiURL(_ baseURL: String, _ path: String) -> URL? {
    let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let base = URL(string: trimmed), let scheme = base.scheme?.lowercased(),
          ["http", "https"].contains(scheme), base.host != nil else { return nil }
    return base.appendingPathComponent(path)
}

/// Temporary audio files for the current reading.
enum ClipFiles {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Yap", isDirectory: true)

    static func newURL(_ ext: String) -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Apple (offline)

/// The voices installed on the Mac. Audio is rendered to a file so it plays
/// through the same pipeline as the AI voices; word timings come from the
/// synthesizer's word callbacks, which arrive in order with the audio buffers.
final class AppleEngine: SpeechEngine {
    struct Rewriter {
        var baseURL: String
        var apiKey: String
        var model: String
    }

    let name = "Apple"
    let isRemote = false
    private let preferred: [String: String]
    private let rewriter: Rewriter?

    /// - Parameter preferred: language code → voice identifier ("" = automatic).
    init(preferred: [String: String] = [:], rewriter: Rewriter? = nil) {
        self.preferred = preferred
        self.rewriter = rewriter
    }

    func synthesize(_ chunk: Chunk) async throws -> SpeechClip {
        let voice = voice(for: chunk.language)
        var script: ScriptWriter.Script?
        if let rewriter {
            script = await ScriptWriter.rewrite(chunk, baseURL: rewriter.baseURL, apiKey: rewriter.apiKey,
                                                model: rewriter.model)
        }
        let text = script?.text ?? chunk.text
        var clip = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                AppleRenderJob(text: text, voice: voice) { continuation.resume(with: $0) }.start()
            }
        }
        guard let script else { return clip }
        // The voice's word marks point into the spoken text; carry them over
        // to the original sentences so the island highlights the right words.
        clip.marks = script.segments.map { Self.originalMarks(chunk, spokenSegments: $0, marks: clip.marks,
                                                              duration: clip.duration) }
            ?? CloudEngine.estimatedMarks(chunk.text, duration: clip.duration)
        return clip
    }

    private static func originalMarks(_ chunk: Chunk, spokenSegments: [String], marks: [WordMark],
                                      duration: TimeInterval) -> [WordMark] {
        var offset = 0
        let starts = spokenSegments.enumerated().map { i, segment -> TimeInterval in
            defer { offset += (segment as NSString).length + 1 }
            if i == 0 { return 0 }
            return marks.first { $0.range.location >= offset }?.time ?? duration
        }
        return CloudEngine.mappedMarks(chunk, starts: starts, duration: duration)
    }

    func voice(for language: String?) -> AVSpeechSynthesisVoice? {
        let language = language ?? "en"
        if let id = preferred[language], !id.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        return Self.best(for: language)
    }

    /// Installed voices for a language, without the novelty voices, best first.
    static func installed(for language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && !$0.identifier.contains("speech.synthesis.voice") }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    /// Highest quality voice, preferring the user's region and the system default.
    static func best(for language: String) -> AVSpeechSynthesisVoice? {
        let region = Locale.current.region?.identifier ?? ""
        let fallback = AVSpeechSynthesisVoice(language: language)
        func score(_ voice: AVSpeechSynthesisVoice) -> Int {
            voice.quality.rawValue * 10
                + (voice.language.hasSuffix(region) ? 2 : 0)
                + (voice.identifier == fallback?.identifier ? 1 : 0)
        }
        let natural = installed(for: language).filter { !$0.identifier.contains("eloquence") }
        return natural.max { score($0) < score($1) } ?? fallback
    }

    static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        default: "Compact"
        }
    }
}

private final class AppleRenderJob: NSObject, AVSpeechSynthesizerDelegate {
    private static var running: Set<AppleRenderJob> = []

    private let synthesizer = AVSpeechSynthesizer()
    private let utterance: AVSpeechUtterance
    private let url = ClipFiles.newURL("caf")
    private let completion: (Result<SpeechClip, Error>) -> Void
    private var file: AVAudioFile?
    private var frames: AVAudioFramePosition = 0
    private var sampleRate = 22050.0
    private var marks: [WordMark] = []
    private var finished = false

    init(text: String, voice: AVSpeechSynthesisVoice?, completion: @escaping (Result<SpeechClip, Error>) -> Void) {
        utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        self.completion = completion
    }

    func start() {
        Self.running.insert(self)
        synthesizer.delegate = self
        synthesizer.write(utterance) { [weak self] buffer in self?.receive(buffer) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.finish(SpeechError.noAudio) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                           willSpeakRangeOfSpeechString range: NSRange,
                           utterance: AVSpeechUtterance) {
        marks.append(WordMark(time: Double(frames) / sampleRate, range: range))
    }

    private func receive(_ buffer: AVAudioBuffer) {
        guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
        // An empty buffer marks the end of the utterance.
        guard pcm.frameLength > 0 else { return finish(nil) }
        do {
            if file == nil {
                sampleRate = pcm.format.sampleRate
                file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                       commonFormat: pcm.format.commonFormat,
                                       interleaved: pcm.format.isInterleaved)
            }
            try file?.write(from: pcm)
            frames += AVAudioFramePosition(pcm.frameLength)
        } catch {
            finish(error)
        }
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        file = nil
        Self.running.remove(self)
        if let error {
            completion(.failure(error))
        } else if frames == 0 {
            completion(.failure(SpeechError.noAudio))
        } else {
            completion(.success(SpeechClip(url: url, duration: Double(frames) / sampleRate, marks: marks)))
        }
    }
}

// MARK: - OpenRouter (AI voices)

/// OpenAI-compatible `/audio/speech` endpoint; OpenRouter by default, so one
/// key gives access to Gemini, OpenAI, Voxtral, MAI-Voice and other voices.
final class CloudEngine: SpeechEngine {
    struct Config {
        var baseURL: String
        var apiKey: String
        var model: String
        var voice: String
        var instructions: String
        /// Model that rewrites the text into spoken form first; nil = send it as is.
        var rewriteModel: String?
    }

    let config: Config
    let isRemote = true
    var name: String { config.model.components(separatedBy: "/").last ?? config.model }

    init(config: Config) {
        self.config = config
    }

    /// Models that only return raw PCM audio (Gemini TTS); learned at runtime
    /// for others that reject MP3.
    nonisolated(unsafe) private static var pcmModels: Set<String> = []

    private func needsPCM(_ model: String) -> Bool {
        model.hasPrefix("google/") || Self.pcmModels.contains(model)
    }

    func synthesize(_ chunk: Chunk) async throws -> SpeechClip {
        guard !config.apiKey.isEmpty else { throw SpeechError.missingKey }
        var script: ScriptWriter.Script?
        if let rewriteModel = config.rewriteModel {
            script = await ScriptWriter.rewrite(chunk, baseURL: config.baseURL, apiKey: config.apiKey, model: rewriteModel)
        }
        let spoken = script?.text ?? chunk.text
        var pcm = needsPCM(config.model)
        var (data, response) = try await request(spoken, pcm: pcm)
        if !pcm, response.statusCode == 400, Self.errorMessage(from: data).lowercased().contains("pcm") {
            Self.pcmModels.insert(config.model)
            pcm = true
            (data, response) = try await request(spoken, pcm: true)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SpeechError.server(response.statusCode, Self.errorMessage(from: data))
        }
        guard !data.isEmpty else { throw SpeechError.noAudio }

        let url: URL
        if pcm {
            url = ClipFiles.newURL("wav")
            try Self.wav(fromPCM: data, contentType: response.value(forHTTPHeaderField: "Content-Type")).write(to: url)
        } else {
            url = ClipFiles.newURL("mp3")
            try data.write(to: url)
        }
        let duration = try AVAudioPlayer(contentsOf: url).duration
        let marks = script?.segments.map { Self.mappedMarks(chunk, spokenSegments: $0, duration: duration) }
            ?? Self.estimatedMarks(chunk.text, duration: duration)
        return SpeechClip(url: url, duration: duration, marks: marks)
    }

    private func request(_ text: String, pcm: Bool) async throws -> (Data, HTTPURLResponse) {
        guard let url = apiURL(config.baseURL, "audio/speech") else { throw SpeechError.badBaseURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Yap", forHTTPHeaderField: "X-Title")

        var body: [String: Any] = ["model": config.model, "input": text, "response_format": pcm ? "pcm" : "mp3"]
        if !config.voice.isEmpty { body["voice"] = config.voice }
        if !config.instructions.isEmpty { body["instructions"] = config.instructions }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpeechError.noAudio }
        return (data, http)
    }

    /// Wraps raw 16-bit PCM in a WAV header. Rate and channels come from the
    /// Content-Type ("audio/pcm;rate=24000;channels=1"), defaulting to 24 kHz mono.
    static func wav(fromPCM pcm: Data, contentType: String?) -> Data {
        var rate: UInt32 = 24000
        var channels: UInt16 = 1
        for part in (contentType ?? "").split(separator: ";") {
            let pair = part.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { continue }
            if pair[0] == "rate", let value = UInt32(pair[1]) { rate = value }
            if pair[0] == "channels", let value = UInt16(pair[1]) { channels = value }
        }
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * bitsPerSample / 8
        var header = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + pcm.count))
        header.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1))
        append(channels); append(rate); append(rate * UInt32(blockAlign)); append(blockAlign); append(bitsPerSample)
        header.append(contentsOf: Array("data".utf8)); append(UInt32(pcm.count))
        return header + pcm
    }

    /// The endpoint returns no word timings, so estimate them: each word gets
    /// time by its length plus a pause after punctuation, scaled to the clip.
    static func estimatedMarks(_ text: String, duration: TimeInterval) -> [WordMark] {
        let ns = text as NSString
        var words: [(range: NSRange, weight: Double)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            words.append((range, Double(range.length) + 2))
        }
        for i in words.indices.dropLast() {
            let gap = ns.substring(with: NSRange(location: NSMaxRange(words[i].range),
                                                 length: words[i + 1].range.location - NSMaxRange(words[i].range)))
            if gap.contains(where: { ".!?…".contains($0) }) { words[i].weight += 7 }
            else if gap.contains(where: { ",;:–—()".contains($0) }) { words[i].weight += 3.5 }
        }
        let total = max(words.reduce(0) { $0 + $1.weight }, 1)
        var elapsed = 0.0
        return words.map { word in
            defer { elapsed += word.weight }
            return WordMark(time: duration * elapsed / total, range: word.range)
        }
    }

    /// Word timings for the original text when something else was spoken:
    /// each sentence gets the share of the clip its spoken version takes.
    static func mappedMarks(_ chunk: Chunk, spokenSegments: [String], duration: TimeInterval) -> [WordMark] {
        let weights = spokenSegments.map { Double(max($0.count, 1)) + 8 }
        let total = max(weights.reduce(0, +), 1)
        var start = 0.0
        let starts = weights.map { weight -> TimeInterval in
            defer { start += duration * weight / total }
            return start
        }
        return mappedMarks(chunk, starts: starts, duration: duration)
    }

    /// Spreads each original sentence's words from its start time to the next one's.
    static func mappedMarks(_ chunk: Chunk, starts: [TimeInterval], duration: TimeInterval) -> [WordMark] {
        let source = chunk.text as NSString
        var marks: [WordMark] = []
        for (i, (sentence, start)) in zip(chunk.sentences, starts).enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] : duration
            let local = estimatedMarks(source.substring(with: sentence.spoken), duration: max(end - start, 0))
            marks += local.map {
                WordMark(time: start + $0.time,
                         range: NSRange(location: sentence.spoken.location + $0.range.location, length: $0.range.length))
            }
        }
        return marks
    }

    private static func errorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    /// Checks an API key; nil when it works, otherwise a short reason.
    static func checkKey(_ key: String, baseURL: String) async -> String? {
        guard let url = apiURL(baseURL, "key") else { return "Basis-URL ungültig" }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return "Keine Verbindung" }
        switch status {
        case 200: return nil
        case 401, 403: return "Key ungültig"
        default: return "Fehler \(status)"
        }
    }

    struct Model: Identifiable, Hashable {
        let id: String
        let name: String
        let voices: [String]
    }

    /// Speech models available on OpenRouter.
    static func fetchModels(baseURL: String) async throws -> [Model] {
        guard let endpoint = apiURL(baseURL, "models"),
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw SpeechError.badBaseURL
        }
        components.queryItems = [URLQueryItem(name: "output_modalities", value: "speech")]
        guard let url = components.url else { throw SpeechError.badBaseURL }
        let (data, _) = try await URLSession.shared.data(from: url)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entries = json?["data"] as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let id = entry["id"] as? String else { return nil }
            let voices = (entry["supported_voices"] as? [Any])?.compactMap { voice -> String? in
                if let s = voice as? String { return s }
                return (voice as? [String: Any])?["id"] as? String
            } ?? []
            return Model(id: id, name: entry["name"] as? String ?? id, voices: voices)
        }
        .sorted { $0.name < $1.name }
    }

    /// Known voices per model family, for when the models API lists none.
    static func suggestedVoices(for model: String) -> [String] {
        if model.hasPrefix("openai/") {
            return ["alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse", "marin", "cedar"]
        }
        if model.hasPrefix("google/") && model.contains("tts") {
            return ["Kore", "Puck", "Charon", "Aoede", "Fenrir", "Leda", "Orus", "Zephyr"]
        }
        return []
    }
}
