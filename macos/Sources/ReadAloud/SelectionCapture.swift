import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Gets the selected text from the frontmost app.
///
/// Order depends on the app (see docs/architecture.md, section 3):
/// - Chromium / Electron / Firefox: ⌘C first (they hide text from Accessibility unless a screen
///   reader is running), then Accessibility.
/// - Everything else, terminals included: Accessibility first, then ⌘C. In macOS terminals ⌘C
///   copies; it is ⌃C that interrupts, and ReadAloud never sends ⌃C.
///
/// The ⌘C path saves every pasteboard item first and restores it afterwards.
enum SelectionCapture {
    struct Result {
        let text: String
        let method: String
        let app: String
    }

    enum Failure: Error, CustomStringConvertible {
        case noPermission, noText(app: String), secureInput(app: String)
        var description: String {
            switch self {
            case .noPermission: return "ReadAloud needs Accessibility permission (System Settings → Privacy & Security → Accessibility)."
            case let .noText(app): return "No selected text found in \(app)."
            case let .secureInput(app): return "\(app) is in secure input mode (a password field?), so other apps can't read or copy from it."
            }
        }
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestPermission() -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    private static let copyFirstBundles: [String] = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "org.chromium.Chromium",
        "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92" /* Cursor */,
        "com.tinyspeck.slackmacgap", "com.hnc.Discord", "notion.id", "com.anthropic.claudefordesktop",
        "com.openai.chat", "md.obsidian", "com.figma.Desktop", "com.microsoft.teams2",
    ]

    /// True for browsers and Electron/Chromium-based apps.
    static func prefersCopy(_ app: NSRunningApplication) -> Bool {
        let id = app.bundleIdentifier ?? ""
        if copyFirstBundles.contains(where: { id.hasPrefix($0) }) { return true }
        if let url = app.bundleURL {
            let fw = url.appendingPathComponent("Contents/Frameworks")
            for name in ["Electron Framework.framework", "Chromium Embedded Framework.framework"]
            where FileManager.default.fileExists(atPath: fw.appendingPathComponent(name).path) { return true }
        }
        return false
    }

    /// Call off the main thread: it waits for the hotkey to be released and for the copy to land.
    static func capture(hotkey: KeyCombo?) throws -> Result {
        guard isTrusted else { throw Failure.noPermission }
        guard let app = frontmostApp() else { throw Failure.noText(app: "the front app") }
        Log.write("capture: front app \(app.bundleIdentifier ?? "?") pid \(app.processIdentifier), copy-first \(prefersCopy(app))")
        let name = app.localizedName ?? app.bundleIdentifier ?? "the front app"
        let methods: [(String, () -> String?)] = prefersCopy(app)
            ? [("copy", { copySelection(hotkey: hotkey) }), ("accessibility", { axSelectedText(pid: app.processIdentifier) })]
            : [("accessibility", { axSelectedText(pid: app.processIdentifier) }), ("copy", { copySelection(hotkey: hotkey) })]
        for (method, get) in methods {
            if let t = get(), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Result(text: t, method: method, app: name)
            }
        }
        if IsSecureEventInputEnabled() { throw Failure.secureInput(app: name) }
        throw Failure.noText(app: name)
    }

    /// The app that has keyboard focus. NSWorkspace.frontmostApplication is only updated on the main
    /// run loop, so read off the main thread it can be stale (it reported System Settings while our
    /// own test window was in front). Ask Accessibility first, which is always current.
    static func frontmostApp() -> NSRunningApplication? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.5)
        var app: CFTypeRef?
        if AXUIElementCopyAttributeValue(sys, kAXFocusedApplicationAttribute as CFString, &app) == .success,
           let a = app, CFGetTypeID(a) == AXUIElementGetTypeID() {
            var pid: pid_t = 0
            if AXUIElementGetPid(a as! AXUIElement, &pid) == .success, let r = NSRunningApplication(processIdentifier: pid) {
                return r
            }
        }
        if Thread.isMainThread { return NSWorkspace.shared.frontmostApplication }
        return DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication }
    }

    // MARK: Accessibility

    static func axSelectedText(pid: pid_t) -> String? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.5)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return nil }
        let element = el as! AXUIElement
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
           let s = value as? String, !s.isEmpty { return s }
        // Some text views only expose the selected range.
        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let rv = rangeValue, CFGetTypeID(rv) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(rv as! AXValue, .cfRange, &range), range.length > 0 {
                var out: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                              rv, &out) == .success, let s = out as? String { return s }
            }
        }
        return nil
    }

    // MARK: ⌘C with pasteboard save and restore

    static func copySelection(hotkey: KeyCombo?) -> String? {
        waitForRelease(hotkey, timeout: 2.0)
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        let before = pb.changeCount
        postCopy()
        let deadline = Date().addingTimeInterval(0.8)
        while pb.changeCount == before && Date() < deadline { usleep(10_000) }
        guard pb.changeCount != before else { return nil } // nothing selected: pasteboard untouched
        let text = pb.string(forType: .string)
        restore(pb, saved)
        return text
    }

    /// Waits until the hotkey's key and modifiers are physically released, so they don't mix with ⌘C.
    static func waitForRelease(_ hotkey: KeyCombo?, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let flags = CGEventSource.flagsState(.hidSystemState)
            let mods = KeyCombo.carbon(flags)
            let keyDown = hotkey.map { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0.keyCode)) } ?? false
            if mods == 0 && !keyDown { break }
            usleep(10_000)
        }
        usleep(30_000)
    }

    private static func postCopy() {
        let src = CGEventSource(stateID: .privateState) // clean modifier state, independent of keys held
        let c = CGKeyCode(kVK_ANSI_C)
        let cmd = CGKeyCode(kVK_Command)
        // One event at a time, ~15 ms apart (key-remapping tools can reorder bursts).
        for (key, down, flags) in [(cmd, true, CGEventFlags.maskCommand), (c, true, .maskCommand),
                                   (c, false, .maskCommand), (cmd, false, [])] as [(CGKeyCode, Bool, CGEventFlags)] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) {
                e.flags = flags
                e.post(tap: .cghidEventTap)
            }
            usleep(15_000)
        }
    }

    typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    static func snapshot(_ pb: NSPasteboard) -> Snapshot {
        (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    static func restore(_ pb: NSPasteboard, _ saved: Snapshot) {
        pb.clearContents()
        guard !saved.isEmpty else { return }
        let items: [NSPasteboardItem] = saved.map { types in
            let item = NSPasteboardItem()
            for (t, data) in types { item.setData(data, forType: t) }
            // Tell clipboard managers (nspasteboard.org convention) not to record the restore again.
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            return item
        }
        pb.writeObjects(items)
    }
}
