import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// Finds where a range of the captured text is on screen (global top-left coordinates).
protocol TextLocator {
    func rects(for range: NSRange) -> [CGRect]
}

struct CapturedText {
    let text: String
    let locator: TextLocator?
}

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func promptAccessibility() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Opens System Settings at the matching Privacy & Security list.
    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ url: String) {
        NSWorkspace.shared.open(URL(string: url)!)
    }
}

enum TextCapture {
    /// The selected text in the frontmost app: through the Accessibility API
    /// when the app supports it (also gives us on-screen positions), otherwise
    /// by copying the selection and restoring the clipboard afterwards.
    @MainActor
    static func selection() async -> CapturedText? {
        let app = NSWorkspace.shared.frontmostApplication
        if !prefersCopy(app), let captured = fromAccessibility() { return captured }
        if let text = await viaClipboard() { return CapturedText(text: text, locator: nil) }
        return nil
    }

    /// Terminals drawn on the GPU (or in a web view, like VS Code's integrated
    /// terminal) and Electron editors report no or only partial selections
    /// through Accessibility, so copying is the reliable way there.
    private static let copyFirstApps: Set<String> = [
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
        "dev.warp.Warp-Stable", "dev.warp.Warp", "dev.zed.Zed", "dev.zed.Zed-Preview",
    ]

    private static func prefersCopy(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        if let id = app.bundleIdentifier, copyFirstApps.contains(id) { return true }
        // Electron apps: VS Code, Cursor, Windsurf, Obsidian, Slack, …
        guard let bundle = app.bundleURL else { return false }
        let electron = bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        return FileManager.default.fileExists(atPath: electron.path)
    }

    static func clipboard() -> String? {
        NSPasteboard.general.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func fromAccessibility() -> CapturedText? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 1)
        if let app = NSWorkspace.shared.frontmostApplication {
            // Electron apps only expose their text when asked.
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                         "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let focused = element(system, kAXFocusedUIElementAttribute),
              let text = value(focused, kAXSelectedTextAttribute) as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var locator: TextLocator?
        if let rangeValue = value(focused, kAXSelectedTextRangeAttribute),
           CFGetTypeID(rangeValue) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(rangeValue as! AXValue, .cfRange, &range),
               range.length == (text as NSString).length {
                locator = AXLocator(element: focused, base: range.location, text: text as NSString)
            }
        }
        return CapturedText(text: text, locator: locator)
    }

    @MainActor
    private static func viaClipboard() async -> String? {
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.pasteboardItems?.map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        } ?? []
        let before = pasteboard.changeCount

        // Wait until ⌥⇧ from the shortcut are released, so the app sees a
        // plain ⌘C (some apps read the live modifier state).
        for _ in 0..<30 {
            let held = CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskAlternate, .maskShift, .maskControl])
            if held.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(15))
        }

        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }

        for _ in 0..<40 where pasteboard.changeCount == before {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard pasteboard.changeCount != before else { return nil }
        let text = pasteboard.string(forType: .string)

        pasteboard.clearContents()
        if !saved.isEmpty { pasteboard.writeObjects(saved) }
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    fileprivate static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Asks the app where the text is on screen. Words are measured one by one and
/// merged into lines, so the highlight hugs the text instead of boxing a paragraph.
private struct AXLocator: TextLocator {
    let element: AXUIElement
    let base: Int
    let text: NSString

    func rects(for range: NSRange) -> [CGRect] {
        var words: [NSRange] = []
        text.enumerateSubstrings(in: range, options: [.byWords, .substringNotRequired]) { _, r, _, _ in
            words.append(r)
        }
        guard !words.isEmpty, words.count <= 150 else { return bounds(range).map { [$0] } ?? [] }

        var lines: [CGRect] = []
        for word in words {
            guard let rect = bounds(word) else { continue }
            if let last = lines.last,
               abs(last.midY - rect.midY) < min(last.height, rect.height) / 2,
               rect.minX >= last.minX - 2 {
                lines[lines.count - 1] = last.union(rect)
            } else {
                lines.append(rect)
            }
        }
        if lines.isEmpty, let rect = bounds(range) { return [rect] }
        return lines
    }

    private func bounds(_ range: NSRange) -> CGRect? {
        var cfRange = CFRange(location: base + range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         parameter, &result) == .success,
              let result, CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(result as! AXValue, .cgRect, &rect),
              rect.width > 1, rect.height > 1, rect.height < 300 else { return nil }
        return rect
    }
}

/// Converts a rect in global top-left screen coordinates (Accessibility API,
/// screencapture) to Cocoa's bottom-left coordinates.
func cocoaRect(fromTopLeft rect: CGRect) -> CGRect {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
}

// MARK: - Highlight overlay

/// Click-through windows that mark the sentence being read, directly on screen.
@MainActor
final class HighlightOverlay {
    static let shared = HighlightOverlay()

    private var windows: [NSWindow] = []
    private var rects: [CGRect] = []

    func begin() {
        rects = []
        if windows.isEmpty {
            windows = NSScreen.screens.map(makeWindow)
        }
        redraw()
    }

    func highlight(_ rects: [CGRect]) {
        self.rects = rects
        redraw()
    }

    func end() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        rects = []
    }

    private func redraw() {
        for window in windows {
            guard let view = window.contentView as? HighlightView else { continue }
            let origin = window.frame.origin
            func local(_ rect: CGRect) -> CGRect {
                cocoaRect(fromTopLeft: rect).offsetBy(dx: -origin.x, dy: -origin.y)
            }
            view.rects = rects.map(local)
            view.needsDisplay = true
            window.orderFrontRegardless()
        }
    }

    private func makeWindow(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.sharingType = .none
        window.contentView = HighlightView(frame: CGRect(origin: .zero, size: screen.frame.size))
        return window
    }
}

private final class HighlightView: NSView {
    var rects: [CGRect] = []

    override func draw(_ dirtyRect: NSRect) {
        for rect in rects {
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: -2), xRadius: 4, yRadius: 4)
            NSColor.yapAccent.withAlphaComponent(0.22).setFill()
            path.fill()
            path.lineWidth = 2
            NSColor.yapAccent.withAlphaComponent(0.9).setStroke()
            path.stroke()
        }

        // A small marker in front of the first line, so the eye finds it fast.
        if let first = rects.max(by: { $0.maxY < $1.maxY }) {
            let size = min(max(first.height * 0.5, 8), 14)
            let x = first.minX - size - 8
            let y = first.midY
            let marker = NSBezierPath()
            marker.move(to: CGPoint(x: x, y: y + size / 2))
            marker.line(to: CGPoint(x: x + size, y: y))
            marker.line(to: CGPoint(x: x, y: y - size / 2))
            marker.close()
            NSColor.yapAccent.setFill()
            marker.fill()
        }
    }
}

