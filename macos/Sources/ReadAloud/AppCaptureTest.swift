import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// `ReadAloud --app-capture`: selects a unique sentence in real apps and reads it back.
///
/// Safety (CLAUDE.md rules 1, 2 and 5):
/// - Browsers and VS Code are started as **separate instances with throwaway profiles**, so HP's own
///   windows, tabs and sessions are never touched; they are quit afterwards by the PID we started.
/// - TextEdit and Safari are only tested if they are not already running; we quit them by PID.
/// - Terminal: a new window of ours, selection set through Accessibility and read through
///   Accessibility only. No key is ever sent to a terminal. Our window is closed with its close button.
/// - Keys (the hotkey, and ⌘A in VS Code) are only sent after checking that the focused window
///   belongs to the process we started and has our marker in its title.
/// - The pasteboard is compared before and after every app.
final class AppCaptureTest {
    enum Kind { case browser, textEdit, vscode, terminal }

    struct Target {
        let name: String
        let bundle: String
        let kind: Kind
        var args: (_ profile: String, _ file: URL) -> [String] = { _, _ in [] }
    }

    static let targets: [Target] = [
        Target(name: "TextEdit", bundle: "com.apple.TextEdit", kind: .textEdit),
        Target(name: "Safari", bundle: "com.apple.Safari", kind: .browser),
        Target(name: "Chrome", bundle: "com.google.Chrome", kind: .browser) { p, f in
            ["--user-data-dir=\(p)", "--no-first-run", "--no-default-browser-check", "--new-window", f.absoluteString] },
        Target(name: "Brave", bundle: "com.brave.Browser", kind: .browser) { p, f in
            ["--user-data-dir=\(p)", "--no-first-run", "--no-default-browser-check", "--new-window", f.absoluteString] },
        Target(name: "Firefox", bundle: "org.mozilla.firefox", kind: .browser) { p, f in
            ["-no-remote", "-new-instance", "-profile", p, f.absoluteString] },
        Target(name: "VS Code", bundle: "com.microsoft.VSCode", kind: .vscode) { p, f in
            ["--user-data-dir", p + "/data", "--extensions-dir", p + "/ext", "--disable-extensions",
             "--skip-welcome", "--skip-release-notes", "--new-window", f.path] },
        Target(name: "Terminal", bundle: "com.apple.Terminal", kind: .terminal),
    ]

    /// Only run when named in --apps (see the skip reason in run()).
    static let optIn: Set<String> = ["Firefox", "VS Code"]

    private let hotkey: KeyCombo
    private let only: Set<String>?
    var waitCapture: (() -> Result<SelectionCapture.Result, Error>?)!  // set by TestHooks
    private var results: [[String: Any]] = []
    private let work = FileManager.default.temporaryDirectory.appendingPathComponent("readaloud-apptest-\(UUID().uuidString.prefix(8))")

    init(hotkey: KeyCombo, only: Set<String>?) {
        self.hotkey = hotkey
        self.only = only
    }

    /// Runs on a background thread; returns one result per app.
    func run() -> [[String: Any]] {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        for t in Self.targets where only == nil || only!.contains(t.name.lowercased().replacingOccurrences(of: " ", with: "")) {
            if only == nil && Self.optIn.contains(t.name) {
                results.append(["app": t.name, "skipped": "opt-in: a separate test instance never opened a window on the Mac mini (2026-12-01); run with APPS=\(t.name.lowercased().replacingOccurrences(of: " ", with: ""))"])
                continue
            }
            let pbBefore = main { SelectionCapture.snapshot(NSPasteboard.general) }
            var r = runOne(t)
            r["pasteboard_restored"] = main { TestHooks.same(pbBefore, SelectionCapture.snapshot(NSPasteboard.general)) }
            if (r["pasteboard_restored"] as? Bool) == false { r["ok"] = false }
            Log.write("app-capture \(t.name): \(r)")
            results.append(r)
        }
        return results
    }

    private func runOne(_ t: Target) -> [String: Any] {
        var r: [String: Any] = ["app": t.name]
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundle) else {
            r["skipped"] = "not installed"; return r
        }
        let runningBefore = Set(NSRunningApplication.runningApplications(withBundleIdentifier: t.bundle).map(\.processIdentifier))
        if (t.kind == .textEdit || (t.kind == .browser && t.name == "Safari")) && !runningBefore.isEmpty {
            r["skipped"] = "already running (would touch HP's windows)"; return r
        }
        let tag = String(UUID().uuidString.prefix(6))
        let marker = "ReadAloud test \(tag)"
        let sentence = "\(marker): the quick brown fox jumps over the lazy dog."
        r["expected"] = sentence
        let profile = work.appendingPathComponent("profile-\(tag)").path
        try? FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)

        // The document to open.
        let file: URL
        switch t.kind {
        case .browser:
            file = work.appendingPathComponent("readaloud-\(tag).html")
            try? """
            <!doctype html><html><head><meta charset="utf-8"><title>\(marker)</title></head>
            <body style="font:20px sans-serif"><p>Before.</p><p id="t">\(sentence)</p><p>After.</p>
            <script>window.focus(); getSelection().selectAllChildren(document.getElementById('t'));</script></body></html>
            """.write(to: file, atomically: true, encoding: .utf8)
        case .textEdit, .vscode:
            file = work.appendingPathComponent("readaloud-\(tag).txt")
            try? "\(sentence)\n".write(to: file, atomically: true, encoding: .utf8)
        case .terminal:
            let txt = work.appendingPathComponent("readaloud-\(tag).txt")
            try? "\(sentence)\n".write(to: txt, atomically: true, encoding: .utf8)
            file = work.appendingPathComponent("readaloud-\(tag).command")
            try? "#!/bin/sh\nclear\ncat '\(txt.path)'\nexit 0\n".write(to: file, atomically: true, encoding: .utf8)
            chmod(file.path, 0o755)
        }

        // Launch.
        var launched: NSRunningApplication?
        let sem = DispatchSemaphore(value: 0)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.arguments = t.args(profile, file)
        let separateInstance = !cfg.arguments.isEmpty
        cfg.createsNewApplicationInstance = separateInstance
        let done: (NSRunningApplication?, Error?) -> Void = { app, err in
            launched = app
            if let err { r["launch_error"] = "\(err)" }
            sem.signal()
        }
        if separateInstance {
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg, completionHandler: done)
        } else {
            NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: cfg, completionHandler: done)
        }
        // A first launch with a fresh profile can be slow (Firefox took over 20 s).
        _ = sem.wait(timeout: .now() + 60)
        if launched == nil {
            // The completion never came: adopt the instance we started, so it is still cleaned up.
            launched = NSRunningApplication.runningApplications(withBundleIdentifier: t.bundle)
                .first { !runningBefore.contains($0.processIdentifier) }
        }
        guard let app = launched else { r["ok"] = false; r["error"] = "launch failed"; return r }
        let pid = app.processIdentifier
        let weStartedIt = !runningBefore.contains(pid)
        defer {
            if t.kind == .terminal {
                closeWindows(pid: pid, titleContains: tag)
            } else if weStartedIt {
                app.terminate()
                if !waitFor(8, { app.isTerminated }) { app.forceTerminate() }
            }
        }

        // Wait for our window to be focused.
        let ready = waitFor(60) { [self] in
            _ = main { app.activate() }
            return focusedApp() == pid && (focusedWindowTitle(pid)?.contains(t.kind == .browser ? marker : tag) ?? false)
        }
        guard ready else {
            r["ok"] = false
            r["error"] = "our window never came to the front (focused pid \(focusedApp().map(String.init) ?? "?"), ours \(pid), our windows: \(windowTitles(pid)))"
            return r
        }
        usleep(800_000) // let the page/document settle

        // Select the sentence.
        switch t.kind {
        case .browser:
            // The page selects the sentence itself; make sure the page, not the address bar, has focus
            // (Safari sometimes leaves focus in the address bar for file:// URLs).
            focusWebArea(pid: pid)
            usleep(300_000)
        case .textEdit:
            if !axSelect(pid: pid, text: sentence) { r["ok"] = false; r["error"] = "could not select via Accessibility"; return r }
        case .vscode:
            guard isOurs(pid, tag) else { r["ok"] = false; r["error"] = "not our window; no keys sent"; return r }
            postKey(CGKeyCode(kVK_ANSI_A), .maskCommand) // Select All in our own throwaway editor window
            usleep(300_000)
        case .terminal:
            guard axSelect(pid: pid, text: sentence) else {
                r["ok"] = false; r["error"] = "Terminal: could not select via Accessibility"; return r
            }
            // Accessibility only: no hotkey, no ⌘C, nothing typed into a terminal.
            let got = SelectionCapture.axSelectedText(pid: pid)
            r["method"] = "accessibility (read directly)"
            r["captured"] = got ?? NSNull()
            r["ok"] = got?.trimmingCharacters(in: .whitespacesAndNewlines) == sentence
            return r
        }

        // Press the real hotkey and wait for the app to capture.
        guard isOurs(pid, t.kind == .browser ? marker : tag) else { r["ok"] = false; r["error"] = "not our window; no keys sent"; return r }
        postKey(CGKeyCode(hotkey.keyCode), hotkey.cgFlags)
        switch waitCapture() {
        case let .success(c)?:
            r["method"] = c.method
            r["captured"] = c.text
            r["ok"] = c.text.trimmingCharacters(in: .whitespacesAndNewlines) == sentence
        case let .failure(e)?:
            r["ok"] = false; r["error"] = "\(e)"
        case nil:
            r["ok"] = false; r["error"] = "no capture within 10 s"
        }
        return r
    }

    // MARK: helpers

    private func main<T>(_ f: () -> T) -> T { Thread.isMainThread ? f() : DispatchQueue.main.sync(execute: f) }

    private func waitFor(_ seconds: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if cond() { return true }; usleep(200_000) }
        return false
    }

    private func focusedApp() -> pid_t? { SelectionCapture.frontmostApp()?.processIdentifier }

    private func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 1)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXFocusedWindowAttribute as CFString, &w) == .success, let w else { return nil }
        return (w as! AXUIElement)
    }

    private func focusedWindowTitle(_ pid: pid_t) -> String? {
        guard let w = focusedWindow(pid) else { return nil }
        var t: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
        return t as? String
    }

    private func windowTitles(_ pid: pid_t) -> [String] {
        let a = AXUIElementCreateApplication(pid)
        var ws: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &ws) == .success, let wins = ws as? [AXUIElement] else { return [] }
        return wins.map { w in
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return t as? String ?? "?"
        }
    }

    private func isOurs(_ pid: pid_t, _ tag: String) -> Bool {
        focusedApp() == pid && (focusedWindowTitle(pid)?.contains(tag) ?? false)
    }

    private func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }

    private func focusWebArea(pid: pid_t) {
        guard let w = focusedWindow(pid) else { return }
        var queue: [AXUIElement] = [w]
        var seen = 0
        while !queue.isEmpty && seen < 400 {
            let el = queue.removeFirst()
            seen += 1
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
            if (role as? String) == "AXWebArea" {
                AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                return
            }
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let k = kids as? [AXUIElement] {
                queue += k
            }
        }
    }

    /// Finds the text area in the focused window that contains `text` and selects it.
    private func axSelect(pid: pid_t, text: String) -> Bool {
        guard let w = focusedWindow(pid) else { return false }
        var queue: [AXUIElement] = [w]
        var seen = 0
        while !queue.isEmpty && seen < 400 {
            let el = queue.removeFirst()
            seen += 1
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXTextAreaRole as String {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success, let s = v as? String {
                    let r = (s as NSString).range(of: text)
                    if r.location != NSNotFound {
                        var cf = CFRange(location: r.location, length: r.length)
                        if let val = AXValueCreate(.cfRange, &cf) {
                            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                            if AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, val) == .success {
                                usleep(200_000)
                                return true
                            }
                        }
                    }
                }
            }
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let k = kids as? [AXUIElement] {
                queue += k
            }
        }
        return false
    }

    /// Presses the close button of this app's windows whose title contains `titleContains`.
    private func closeWindows(pid: pid_t, titleContains: String) {
        let a = AXUIElementCreateApplication(pid)
        var ws: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &ws) == .success, let wins = ws as? [AXUIElement] else { return }
        for w in wins {
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            guard let title = t as? String, title.contains(titleContains) else { continue }
            var b: CFTypeRef?
            if AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &b) == .success, let b {
                AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
            }
        }
    }
}
