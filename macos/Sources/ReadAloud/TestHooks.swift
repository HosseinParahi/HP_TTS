import AppKit
import Carbon.HIToolbox
import ReadAloudCore

/// Self-contained test modes. They only touch windows this process opens, never send keys unless
/// this app's own test window is frontmost and key, and leave the pasteboard as they found it.
final class TestHooks {
    enum Mode: String {
        case selftest = "--selftest", e2e = "--e2e", checkHotkey = "--check-hotkey", holdHotkey = "--hold-hotkey"
        case appCapture = "--app-capture"
    }

    /// In --app-capture, captures are checked but not spoken.
    var suppressSpeech: Bool { mode == .appCapture }
    private let captureLock = NSCondition()
    private var lastCapture: Result<SelectionCapture.Result, Error>?

    private func startAppCapture() {
        guard SelectionCapture.isTrusted else { done(false, "Accessibility permission not granted to this app"); return }
        let only = arg("--apps").map { Set($0.lowercased().split(separator: ",").map(String.init)) }
        let test = AppCaptureTest(hotkey: Settings.load().hotkey, only: only)
        test.waitCapture = { [weak self] in
            guard let self else { return nil }
            captureLock.lock()
            defer { lastCapture = nil; captureLock.unlock() }
            let end = Date().addingTimeInterval(10)
            while lastCapture == nil && captureLock.wait(until: end) {}
            return lastCapture
        }
        Thread.detachNewThread { [weak self] in
            let results = test.run()
            DispatchQueue.main.async {
                guard let self else { return }
                self.report["apps"] = results
                let failed = results.filter { $0["skipped"] == nil && ($0["ok"] as? Bool) != true }.map { $0["app"] as? String ?? "?" }
                self.done(failed.isEmpty, failed.isEmpty ? "" : "failed: \(failed.joined(separator: ", "))")
            }
        }
    }

    private func deliver(_ r: Result<SelectionCapture.Result, Error>) {
        captureLock.lock(); lastCapture = r; captureLock.signal(); captureLock.unlock()
    }

    static func mode(from args: [String]) -> Mode? { args.lazy.compactMap { Mode(rawValue: $0) }.first }

    let mode: Mode
    private let args: [String]
    private var report: [String: Any] = [:]
    private var steps: [String] = []
    private weak var app: AppDelegate?
    private var window: NSWindow?
    private var textView: NSTextView?
    private var expected = ""
    private var pasteboardBefore: SelectionCapture.Snapshot = []
    private var stage = 0
    private var held: GlobalHotkey?

    init(mode: Mode, arguments: [String]) {
        self.mode = mode
        args = arguments
        report["mode"] = mode.rawValue
        // Overall timeout so a stuck test never lingers.
        let limit: Double = mode == .appCapture ? 600 : 60
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { [weak self] in self?.done(false, "timed out") }
    }

    private func arg(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private func log(_ s: String) { steps.append(s); Log.write("test: \(s)") }

    func done(_ ok: Bool, _ msg: String = "") {
        guard report["ok"] == nil else { return }
        report["ok"] = ok
        report["steps"] = steps
        if !msg.isEmpty { report["message"] = msg }
        if !pasteboardBefore.isEmpty || mode == .e2e {
            let after = SelectionCapture.snapshot(NSPasteboard.general)
            report["pasteboard_restored"] = Self.same(pasteboardBefore, after)
        }
        let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if let path = arg("--report") { try? data.write(to: URL(fileURLWithPath: path)) }
        print(String(decoding: data, as: UTF8.self))
        window?.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(ok ? 0 : 1) }
    }

    /// Compare pasteboards, ignoring the transient marker the restore adds.
    static func same(_ a: SelectionCapture.Snapshot, _ b: SelectionCapture.Snapshot) -> Bool {
        let marker = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let strip = { (s: SelectionCapture.Snapshot) in s.map { $0.filter { $0.key != marker } } }
        return strip(a) == strip(b)
    }

    // MARK: AppDelegate callbacks

    func launched(_ app: AppDelegate) {
        self.app = app
        report["accessibility"] = SelectionCapture.isTrusted
        report["post_event_access"] = CGPreflightPostEventAccess()
        report["listen_event_access"] = CGPreflightListenEventAccess()
        switch mode {
        case .checkHotkey: checkHotkeys()
        case .holdHotkey: holdHotkey()
        case .appCapture: startAppCapture()
        default: break
        }
    }

    func engineLoaded() {
        guard let app else { return }
        switch mode {
        case .selftest:
            let text = sampleParagraph()
            report["voice"] = Settings.load().voice.rawValue
            log("speaking \(text.count) chars")
            app.speak(text)
        case .e2e:
            guard SelectionCapture.isTrusted else { done(false, "Accessibility permission not granted to this app"); return }
            pasteboardBefore = SelectionCapture.snapshot(NSPasteboard.general)
            openTestWindow()
        default: break
        }
    }

    func engineFailed(_ e: Error) { done(false, "voice failed to load: \(e)") }

    func speakingStarted(_ ttfa: Double) {
        report["time_to_first_audio_s"] = ttfa
        log(String(format: "speaking, first audio after %.3fs", ttfa))
        if mode == .e2e && stage == 1 {
            stage = 2
            // Press the hotkey again to stop.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.pressHotkey() }
        }
    }

    func speakingFinished() {
        switch mode {
        case .selftest: done(true)
        case .e2e where stage == 2:
            log("stopped by the hotkey")
            stage = 3
            copyPathTest()
        default: break
        }
    }

    func captured(_ r: SelectionCapture.Result) {
        report["captured_method"] = r.method
        report["captured_text"] = r.text
        log("captured via \(r.method) from \(r.app)")
        if mode == .appCapture { deliver(.success(r)); return }
        if mode == .e2e && r.text != expected { done(false, "captured \"\(r.text)\", expected \"\(expected)\"") }
        if mode == .e2e { stage = 1 }
    }

    func captureFailed(_ e: Error) {
        if mode == .appCapture { deliver(.failure(e)); return }
        if mode == .e2e { done(false, "capture failed: \(e)") } }

    // MARK: e2e

    private func openTestWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "ReadAloud test window"
        let tv = NSTextView(frame: w.contentView!.bounds.insetBy(dx: 12, dy: 12))
        let full = "Before. The quick brown fox jumps over the lazy dog. After."
        expected = "The quick brown fox jumps over the lazy dog."
        tv.string = full
        tv.font = .systemFont(ofSize: 15)
        w.contentView!.addSubview(tv)
        w.center()
        window = w
        textView = tv
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(tv)
        tv.setSelectedRange((full as NSString).range(of: expected))
        log("opened test window")
        waitUntilFrontmost(tries: 40) { [weak self] in self?.pressHotkey() }
    }

    private func isOurWindowFront() -> Bool {
        SelectionCapture.frontmostApp()?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            && window?.isKeyWindow == true
    }

    private func waitUntilFrontmost(tries: Int, then: @escaping () -> Void) {
        if isOurWindowFront() { then(); return }
        if tries == 0 { done(false, "test window never became frontmost; no keys were sent"); return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.waitUntilFrontmost(tries: tries - 1, then: then) }
    }

    /// Sends the real hotkey through the system (so it goes via Carbon like a key press would).
    private func pressHotkey() {
        guard isOurWindowFront() else { done(false, "test window not frontmost; refusing to send keys"); return }
        let combo = Settings.load().hotkey
        log("pressing \(combo.display)")
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(combo.keyCode), keyDown: down)
            e?.flags = combo.cgFlags
            e?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }

    private func copyPathTest() {
        guard isOurWindowFront() else { done(false, "test window not frontmost; refusing to send ⌘C"); return }
        DispatchQueue.global().async { [weak self] in
            let t = SelectionCapture.copySelection(hotkey: nil)
            DispatchQueue.main.async {
                guard let self else { return }
                self.report["copy_path_text"] = t ?? NSNull()
                if t == self.expected {
                    self.log("⌘C path returned the selection")
                    self.done(Self.same(self.pasteboardBefore, SelectionCapture.snapshot(NSPasteboard.general)),
                              "")
                } else {
                    self.done(false, "⌘C path returned \(t ?? "nil")")
                }
            }
        }
    }

    // MARK: selftest

    private func sampleParagraph() -> String {
        var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        while dir.path != "/" {
            let f = dir.appendingPathComponent("shared/texts.json")
            if let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: String],
               let p = j["paragraph"] { return p }
            dir.deleteLastPathComponent()
        }
        return "Reading aloud is one of the oldest ways people have shared stories and ideas. A good voice makes long articles easier to follow."
    }

    // MARK: hotkey checks

    private func holdHotkey() {
        // Holds ⌃⌥⇧F12 so another instance's --check-hotkey can see a real conflict with another app.
        let c = KeyCombo(keyCode: UInt32(kVK_F12), modifiers: UInt32(controlKey | optionKey | shiftKey))
        held = try? GlobalHotkey(c) {}
        report["held"] = held != nil ? c.display : "failed"
        print("holding \(c.display)"); fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(arg("--seconds") ?? "20")!) { [weak self] in self?.done(true) }
    }

    private func checkHotkeys() {
        func k(_ code: Int, _ m: Int) -> KeyCombo { KeyCombo(keyCode: UInt32(code), modifiers: UInt32(m)) }
        let cases: [(String, KeyCombo)] = [
            ("default", .default),
            ("spotlight", k(kVK_Space, cmdKey)),
            ("screenshot", k(kVK_ANSI_3, cmdKey | shiftKey)),
            ("copy", k(kVK_ANSI_C, cmdKey)),
            ("no_modifier", k(kVK_ANSI_R, 0)),
            ("shift_only", k(kVK_ANSI_R, shiftKey)),
            ("held_by_other_app", k(kVK_F12, controlKey | optionKey | shiftKey)),
            ("free", k(kVK_ANSI_Y, controlKey | optionKey | cmdKey)),
        ]
        var out: [String: Any] = [:]
        for (name, c) in cases {
            let f = HotkeyConflicts.check(c, current: Settings.load().hotkey) // our own registration is not a conflict
            out[name] = ["combo": c.display, "worst": "\(f.map(\.severity).max() ?? .ok)", "messages": f.map(\.message)]
        }
        report["checks"] = out
        done(true)
    }
}
