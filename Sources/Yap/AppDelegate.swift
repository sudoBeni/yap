import AppKit
import Carbon.HIToolbox
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let reader = Reader.shared
    private var readingKeys: [UInt32] = []
    private var subscriptions: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        ClipFiles.clear()  // audio left over from the last run
        _ = Briefing.shared  // keeps earlier briefings in ~/Documents/Yap Briefings
        Projects.shared.refresh()  // Orca's project names, colors and icons
        let mods = optionKey | shiftKey
        HotKeys.shared.register(kVK_ANSI_R, mods) { Self.readSelection() }
        HotKeys.shared.register(kVK_Space, optionKey) { Island.shared.toggleMenuFromKeyboard() }

        Island.shared.start()
        Agents.shared.start()
        Setup.shared.refresh()

        // The reading keys exist only while there is something to control,
        // so ⌥⇧-arrows and esc work as usual in other apps the rest of the time.
        Publishers.CombineLatest(reader.$isActive, reader.$isFinished)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] active in self?.setReadingKeys(active) }
            .store(in: &subscriptions)

        if !Setup.shared.connected || CommandLine.arguments.contains("--menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Island.shared.toggleMenuFromKeyboard() }
        }
        if CommandLine.arguments.contains("--settings") { SettingsWindow.shared.show() }
        // `Yap done / add / merge` changed the items: show it, keeping answers being typed.
        DistributedNotificationCenter.default().addObserver(forName: ItemsCommand.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Items.shared.reload() }
        }
        // A second launch (see main.swift) exits and asks this one to show itself instead.
        DistributedNotificationCenter.default().addObserver(forName: .init("dev.slackers.yap.show"), object: nil, queue: .main) { note in
            let ask = note.object as? String
            MainActor.assumeIsolated {
                if ask == "settings" { SettingsWindow.shared.show() } else if !Island.shared.menuOpen { Island.shared.toggleMenuFromKeyboard() }
            }
        }
    }

    /// A menu bar app has no visible main menu, but text fields only get
    /// ⌘C/⌘V/⌘X/⌘A/⌘Z through one, so install a hidden Edit menu.
    private func installEditMenu() {
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem())
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    static func readSelection() {
        Task { @MainActor in
            guard Permissions.accessibility else {
                Permissions.promptAccessibility()
                Permissions.openAccessibilitySettings()
                return Reader.shared.notify("Yap braucht Zugriff auf die Bedienungshilfen, um Markiertes zu lesen. Schalter bei Yap einschalten.")
            }
            guard let captured = await TextCapture.selection() else {
                return Reader.shared.notify("Nichts markiert. Markiere zuerst Text, dann ⌥⇧R.")
            }
            Reader.shared.read(selection: captured.text, locator: captured.locator)
        }
    }

    private func setReadingKeys(_ active: Bool) {
        readingKeys.forEach(HotKeys.shared.unregister)
        readingKeys = []
        guard active else { return }
        let mods = optionKey | shiftKey
        let bindings: [(Int, Int, () -> Void)] = [
            (kVK_Space, mods, { [reader] in reader.togglePause() }),
            (kVK_UpArrow, mods, { [reader] in reader.changeSpeed(by: 0.1) }),
            (kVK_DownArrow, mods, { [reader] in reader.changeSpeed(by: -0.1) }),
            (kVK_LeftArrow, mods, { [reader] in reader.previousSentence() }),
            (kVK_RightArrow, mods, { [reader] in reader.nextSentence() }),
            (kVK_ANSI_F, mods, { Settings.shared.focusMode.toggle() }),
            // With the big island open, esc closes it and the reading goes on.
            (kVK_Escape, 0, { [reader] in if Island.shared.isBig { Island.shared.closeBig() } else { reader.stop() } }),
        ]
        readingKeys = bindings.compactMap { HotKeys.shared.register($0.0, $0.1, $0.2) }
    }
}

/// System-wide shortcuts via Carbon; these don't need Accessibility access.
final class HotKeys {
    static let shared = HotKeys()
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { HotKeys.shared.handlers[id.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    @discardableResult
    func register(_ keyCode: Int, _ modifiers: Int, _ handler: @escaping () -> Void) -> UInt32? {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: OSType(0x5941_5050), id: id), // "YAPP"
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }
}
