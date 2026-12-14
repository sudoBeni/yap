import AVFoundation
import Foundation
import Security

enum Voice: String, CaseIterable, Identifiable {
    case apple, cloud
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apple: "Apple"
        case .cloud: "KI-Stimme"
        }
    }
}

/// How much of a running turn Yap reads along, besides the final summary.
enum LiveMode: String, CaseIterable, Identifiable {
    /// Only the summary at the end of each reply.
    case off
    /// Also the short messages the agent writes between its steps.
    case messages
    /// Those, plus the agent's thinking where the transcript has it.
    case thinking

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Aus"
        case .messages: "Schritte"
        case .thinking: "Schritte und Denken"
        }
    }
    var detail: String {
        switch self {
        case .off: "Yap liest nur die Zusammenfassung am Ende jeder Antwort vor."
        case .messages: "Yap liest auch mit, was der Agent zwischen seinen Schritten schreibt, damit du eingreifen kannst."
        case .thinking: "Dazu die Denkschritte, sofern Claude sie ins Transkript schreibt. Am meisten dabei, aber viel Text."
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    @Published var voice: Voice { didSet { defaults.set(voice.rawValue, forKey: "voice") } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var announce: Bool { didSet { defaults.set(announce, forKey: "announce") } }
    @Published var live: LiveMode { didSet { defaults.set(live.rawValue, forKey: "live") } }
    /// A short sound when a session starts waiting for you.
    @Published var waitSound: Bool { didSet { defaults.set(waitSound, forKey: "waitSound") } }
    /// After a reading, go on with the other projects' waiting summaries by themselves (else they wait for a click).
    @Published var continueProjects: Bool { didSet { defaults.set(continueProjects, forKey: "continueProjects") } }
    /// Show the text one word at a time at a fixed spot, instead of the paragraph.
    @Published var focusMode: Bool { didSet { defaults.set(focusMode, forKey: "focusMode") } }
    @Published var appleVoiceDE: String { didSet { defaults.set(appleVoiceDE, forKey: "appleVoiceDE") } }
    @Published var appleVoiceEN: String { didSet { defaults.set(appleVoiceEN, forKey: "appleVoiceEN") } }
    /// English text in Kokoro's offline voice instead of the Apple one.
    @Published var kokoro: Bool { didSet { defaults.set(kokoro, forKey: "kokoro"); if kokoro { Kokoro.shared.prepare() } } }
    @Published var kokoroVoice: String { didSet { defaults.set(kokoroVoice, forKey: "kokoroVoice") } }
    @Published var cloudBaseURL: String { didSet { defaults.set(cloudBaseURL, forKey: "cloudBaseURL") } }
    @Published var cloudModel: String { didSet { defaults.set(cloudModel, forKey: "cloudModel") } }
    @Published var cloudVoice: String { didSet { defaults.set(cloudVoice, forKey: "cloudVoice") } }
    /// Marked text (papers, docs) goes through a small language model first,
    /// so formulas, abbreviations and citations come out as spoken words.
    @Published var naturalReading: Bool { didSet { defaults.set(naturalReading, forKey: "naturalReading") } }
    @Published var rewriteModel: String { didSet { defaults.set(rewriteModel, forKey: "rewriteModel") } }
    @Published var apiKey: String { didSet { Keychain.set(apiKey, for: "openrouter") } }
    /// Own voices for Orca bots: Apple voice ids by "<bot>|de" and "<bot>|en" (each chunk is
    /// spoken in its language's voice), AI voice names by bot (they speak both).
    @Published var botAppleVoices: [String: String] { didSet { defaults.set(botAppleVoices, forKey: "botAppleVoices") } }
    @Published var botCloudVoices: [String: String] { didSet { defaults.set(botCloudVoices, forKey: "botCloudVoices") } }

    static let defaultRewriteModel = "anthropic/claude-haiku-5.5"
    static let instructions = "Calm, clear narration. Keep the language of the text."

    private init() {
        voice = Voice(rawValue: defaults.string(forKey: "voice") ?? "") ?? .apple
        speed = defaults.object(forKey: "speed") as? Double ?? 1.1
        announce = defaults.object(forKey: "announce") as? Bool ?? true
        live = LiveMode(rawValue: defaults.string(forKey: "live") ?? "") ?? .off
        waitSound = defaults.object(forKey: "waitSound") as? Bool ?? true
        continueProjects = defaults.object(forKey: "continueProjects") as? Bool ?? false
        focusMode = defaults.bool(forKey: "focusMode")
        appleVoiceDE = defaults.string(forKey: "appleVoiceDE") ?? ""
        appleVoiceEN = defaults.string(forKey: "appleVoiceEN") ?? ""
        kokoro = defaults.object(forKey: "kokoro") as? Bool ?? true
        kokoroVoice = defaults.string(forKey: "kokoroVoice") ?? Kokoro.defaultVoice
        cloudBaseURL = defaults.string(forKey: "cloudBaseURL") ?? "https://openrouter.ai/api/v1"
        cloudModel = defaults.string(forKey: "cloudModel") ?? "google/gemini-3.8-flash-tts"
        cloudVoice = defaults.string(forKey: "cloudVoice") ?? "Kore"
        naturalReading = defaults.object(forKey: "naturalReading") as? Bool ?? true
        rewriteModel = defaults.string(forKey: "rewriteModel") ?? Self.defaultRewriteModel
        apiKey = Keychain.get("openrouter")
        var botApple = defaults.dictionary(forKey: "botAppleVoices") as? [String: String] ?? [:]
        // Earlier one voice per bot: file it under its language.
        for (key, id) in botApple where !key.contains("|") {
            botApple[key] = nil
            if let voice = AVSpeechSynthesisVoice(identifier: id) { botApple[key + "|" + voice.language.prefix(2)] = id }
        }
        botAppleVoices = botApple
        botCloudVoices = defaults.dictionary(forKey: "botCloudVoices") as? [String: String] ?? [:]
        takeOverFromYappy()
    }

    /// First run: takes the voice settings over from Yappy, so nothing has to be set up twice.
    /// Once only, and saved (in its own method, so the properties' observers run): without a key,
    /// it used to come back at every launch and put Yappy's tempo and voices over yours.
    private func takeOverFromYappy() {
        guard !defaults.bool(forKey: "yappyTakenOver") else { return }
        defaults.set(true, forKey: "yappyTakenOver")
        guard apiKey.isEmpty, let yappy = UserDefaults(suiteName: "dev.slackers.yappy") else { return }
        let key = Keychain.get("openrouter", service: "Yappy")
        if !key.isEmpty { apiKey = key }
        if yappy.string(forKey: "engine") == "cloud", !apiKey.isEmpty { voice = .cloud }
        if let model = yappy.string(forKey: "cloudModel") { cloudModel = model }
        if let voice = yappy.string(forKey: "cloudVoice") { cloudVoice = voice }
        if let speed = yappy.object(forKey: "speed") as? Double { self.speed = speed }
        if let id = yappy.string(forKey: "appleVoiceDE") { appleVoiceDE = id }
        if let id = yappy.string(forKey: "appleVoiceEN") { appleVoiceEN = id }
    }

    /// - Parameter rewrite: put the text into spoken form first. Off for
    ///   agent replies, which are already written as speech.
    /// - Parameter bot: the Orca bot speaking, for its own voice.
    func makeEngine(rewrite: Bool, bot: String? = nil) -> SpeechEngine {
        let model = rewriteModel.trimmingCharacters(in: .whitespaces)
        let useRewrite = rewrite && naturalReading && !apiKey.isEmpty && !model.isEmpty
        switch voice {
        case .apple:
            let rewriter: AppleEngine.Rewriter? = useRewrite ? .init(baseURL: cloudBaseURL, apiKey: apiKey, model: model) : nil
            return withKokoro(AppleEngine(preferred: appleVoices(bot: bot), rewriter: rewriter), rewriter: rewriter, bot: bot)
        case .cloud:
            let own = bot.flatMap { botCloudVoices[$0] }.flatMap { $0.isEmpty ? nil : $0 }
            return CloudEngine(config: .init(baseURL: cloudBaseURL, apiKey: apiKey, model: cloudModel, voice: own ?? cloudVoice,
                                             instructions: Self.instructions, rewriteModel: useRewrite ? model : nil))
        }
    }

    func makeFallbackEngine(bot: String? = nil) -> SpeechEngine {
        withKokoro(AppleEngine(preferred: appleVoices(bot: bot)), rewriter: nil, bot: bot)
    }

    /// Kokoro speaks the English chunks, unless it is off or a bot has its own English Apple voice.
    private func withKokoro(_ apple: AppleEngine, rewriter: AppleEngine.Rewriter?, bot: String?) -> SpeechEngine {
        let ownEnglish = bot.flatMap { botAppleVoices[$0 + "|en"] }.map { !$0.isEmpty } ?? false
        guard kokoro, !ownEnglish else { return apple }
        return KokoroEngine(voice: kokoroVoice, fallback: apple, rewriter: rewriter)
    }

    /// Yap's Apple voices; a bot's own ones take their place, per language.
    private func appleVoices(bot: String?) -> [String: String] {
        var preferred = ["de": appleVoiceDE, "en": appleVoiceEN]
        if let bot {
            for language in ["de", "en"] {
                if let id = botAppleVoices[bot + "|" + language], !id.isEmpty { preferred[language] = id }
            }
        }
        return preferred
    }
}

enum Keychain {
    /// Set by developer aids that only draw: a fresh debug build would make the keychain ask for access.
    nonisolated(unsafe) static var offline = false

    static func get(_ account: String, service: String = "Yap") -> String {
        if offline { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func set(_ value: String, for account: String) {
        if offline { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Yap",
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
