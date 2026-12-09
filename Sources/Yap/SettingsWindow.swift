import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        Island.shared.menuOpen = false
        if window == nil {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 560),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Yap"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView())
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    private let bots = Bot.all()
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var setup = Setup.shared
    @ObservedObject private var kokoro = Kokoro.shared
    @State private var models: [CloudEngine.Model] = []
    @State private var keyStatus: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Claude Code") {
                LabeledContent("Verbindung") {
                    HStack {
                        Text(setup.connected ? "Verbunden" : "Nicht verbunden")
                            .foregroundStyle(setup.connected ? Color.primary : Color.orange)
                        Button(setup.connected ? "Trennen" : "Verbinden") {
                            setup.connected ? setup.disconnect() : setup.connect()
                        }
                    }
                }
                Toggle("Zusammenfassungen vorlesen", isOn: $settings.announce)
                Picker("Mitlesen", selection: $settings.live) {
                    ForEach(LiveMode.allCases) { Text($0.title).tag($0) }
                }
                Text(settings.live.detail).font(.caption).foregroundStyle(.secondary)
                Toggle("Ton, wenn eine Session auf dich wartet", isOn: $settings.waitSound)
                Toggle("Andere Projekte danach von selbst vorlesen", isOn: $settings.continueProjects)
                Text(settings.continueProjects
                     ? "Meldet sich ein Projekt, während Yap ein anderes vorliest, wartet es oben in der Notch und kommt danach dran, ein Projekt nach dem anderen."
                     : "Meldet sich ein Projekt, während Yap ein anderes vorliest, wartet es oben in der Notch, bis du es anklickst. So redet nie ein Projekt ins andere.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Fokus: ein Wort nach dem anderen (⌥⇧F)", isOn: $settings.focusMode)
                Text("Zeigt beim Vorlesen das gesprochene Wort immer an derselben Stelle statt des ganzen Absatzes, so müssen die Augen nicht wandern.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Stimme") {
                Picker("Stimme", selection: $settings.voice) {
                    ForEach(Voice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if settings.voice == .apple {
                    applePicker("Deutsch", language: "de", selection: $settings.appleVoiceDE)
                    applePicker("Englisch", language: "en", selection: $settings.appleVoiceEN)
                        .disabled(settings.kokoro)
                    Toggle("Englisch mit Kokoro", isOn: $settings.kokoro)
                    if settings.kokoro {
                        Picker("Kokoro-Sprecher", selection: $settings.kokoroVoice) {
                            ForEach(Kokoro.voices, id: \.self) { Text(kokoroTitle($0)).tag($0) }
                        }
                        Text(kokoroStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Bessere Stimmen: Systemeinstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen verwalten, eine Premium-Stimme laden.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    SecureField("OpenRouter-Key", text: $settings.apiKey)
                    if let keyStatus { Text(keyStatus).font(.caption).foregroundStyle(.secondary) }
                    if models.isEmpty {
                        TextField("Modell", text: $settings.cloudModel)
                    } else {
                        Picker("Modell", selection: $settings.cloudModel) {
                            ForEach(models) { Text($0.name).tag($0.id) }
                            if !models.contains(where: { $0.id == settings.cloudModel }) {
                                Text(settings.cloudModel).tag(settings.cloudModel)
                            }
                        }
                    }
                    let voices = voices(for: settings.cloudModel)
                    if voices.isEmpty {
                        TextField("Sprecher", text: $settings.cloudVoice)
                    } else {
                        Picker("Sprecher", selection: $settings.cloudVoice) {
                            ForEach(voices, id: \.self) { Text($0).tag($0) }
                            if !voices.contains(settings.cloudVoice) { Text(settings.cloudVoice).tag(settings.cloudVoice) }
                        }
                    }
                }
                LabeledContent("Tempo") {
                    HStack {
                        Slider(value: $settings.speed, in: ClipPlayer.speedRange, step: 0.1)
                        Text(settings.speed.formatted(.number.precision(.fractionLength(1...2))) + "×").monospacedDigit()
                    }
                }
            }

            if !bots.isEmpty {
                Section {
                    ForEach(bots) { bot in
                        HStack(spacing: 8) {
                            BotAvatar(bot: bot, size: 22)
                            Text(bot.name).fontWeight(.medium)
                        }
                        botVoicePickers(bot)
                    }
                } header: {
                    Text("Orca-Bots")
                } footer: {
                    Text(settings.voice == .apple
                         ? "Bots liest Yap ganz vor, auch was sie zwischendurch schreiben, mit ihrem Bild in der Notch. Jeder bekommt eine Stimme für Deutsch und eine für Englisch; Yap nimmt pro Satz die passende."
                         : "Bots liest Yap ganz vor, auch was sie zwischendurch schreiben, mit ihrem Bild in der Notch. Die KI-Stimmen sprechen Deutsch und Englisch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Markierten Text vorlesen") {
                LabeledContent("Kürzel") { Text("⌥⇧R").monospaced() }
                Toggle("Natürlich lesen", isOn: $settings.naturalReading)
                Text("Ein kleines Sprachmodell formt den Text zuerst in Sprache um: Formeln in Worten, Abkürzungen ausgeschrieben, Zitate weggelassen. Braucht den OpenRouter-Key, kostet Bruchteile von Rappen.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Bei der Anmeldung starten", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    }
                LabeledContent("Kürzel") {
                    Text("⌥Leertaste Menü · ⌥⇧Leertaste Pause · ⌥⇧← → Satz · ⌥⇧↑ ↓ Tempo · esc Stopp")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 600)
        .task(id: settings.voice) { await loadModels() }
        .task(id: settings.apiKey) { await checkKey() }
        .onAppear { setup.refresh() }
    }

    @ViewBuilder private func botVoicePickers(_ bot: Bot) -> some View {
        if settings.voice == .apple {
            ForEach([("de", "Deutsch"), ("en", "Englisch")], id: \.0) { language, title in
                let key = bot.name + "|" + language
                Picker(title, selection: Binding(get: { settings.botAppleVoices[key] ?? "" },
                                                 set: { settings.botAppleVoices[key] = $0 })) {
                    Text("Wie Yap").tag("")
                    ForEach(AppleEngine.installed(for: language), id: \.identifier) { voice in
                        Text("\(voice.name) (\(AppleEngine.qualityLabel(voice)))").tag(voice.identifier)
                    }
                }
            }
        } else {
            let voices = voices(for: settings.cloudModel)
            Picker("Sprecher", selection: Binding(get: { settings.botCloudVoices[bot.name] ?? "" },
                                                  set: { settings.botCloudVoices[bot.name] = $0 })) {
                Text("Wie Yap").tag("")
                ForEach(voices, id: \.self) { Text($0).tag($0) }
            }
        }
    }

    /// "af_heart" → "Heart · US, weiblich".
    private func kokoroTitle(_ id: String) -> String {
        let code = id.prefix(2)
        let name = id.dropFirst(3).capitalized
        return "\(name) · \(code.first == "b" ? "britisch" : "US"), \(code.last == "f" ? "weiblich" : "männlich")"
    }

    private var kokoroStatus: String {
        let base = "Natürliche Offline-Stimme für englischen Text, auf dem Neural Engine. Deutsch bleibt bei Apple."
        switch kokoro.state {
        case .absent: return base + " Lädt das Modell beim ersten englischen Text einmal herunter, bis dahin spricht Apple."
        case .downloading: return base + " Lädt das Modell gerade herunter; bis es da ist, spricht Apple."
        case .ready: return base
        case .failed(let message): return "Kokoro geht nicht: \(message). Apple spricht stattdessen."
        }
    }

    private func applePicker(_ title: String, language: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Automatisch").tag("")
            ForEach(AppleEngine.installed(for: language), id: \.identifier) { voice in
                Text("\(voice.name) (\(AppleEngine.qualityLabel(voice)))").tag(voice.identifier)
            }
        }
    }

    private func voices(for model: String) -> [String] {
        let listed = models.first { $0.id == model }?.voices ?? []
        return listed.isEmpty ? CloudEngine.suggestedVoices(for: model) : listed
    }

    private func loadModels() async {
        guard settings.voice == .cloud, models.isEmpty else { return }
        models = (try? await CloudEngine.fetchModels(baseURL: settings.cloudBaseURL)) ?? []
    }

    private func checkKey() async {
        guard !settings.apiKey.isEmpty else { return keyStatus = "Einen Key gibt es auf openrouter.ai/keys." }
        // Still typing: the next check takes over, this one says nothing.
        guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
        let status = await CloudEngine.checkKey(settings.apiKey, baseURL: settings.cloudBaseURL) ?? "Key funktioniert."
        if !Task.isCancelled { keyStatus = status }
    }
}
