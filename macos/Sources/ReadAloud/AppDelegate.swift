import AppKit
import ReadAloudCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var settings = Settings.load()
    private var hotkey: GlobalHotkey?
    private let speaker = Speaker()
    private var engineReady = false
    private var engineKey = ""
    private let loadQueue = DispatchQueue(label: "readaloud.load")
    private var settingsWindow: NSWindow?
    private var kokoroVoices: [String] = []
    private var pendingText: String?
    private var capturing = false
    var testHooks: TestHooks?

    func applicationDidFinishLaunching(_ note: Notification) {
        Log.write("ReadAloud \(appVersion) starting (ONNX Runtime \(ORTInfo.version))")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.setAccessibilityLabel("ReadAloud")
        updateIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        speaker.onStart = { [weak self] in
            Log.write(String(format: "speaking (first audio after %.3fs)", self?.speaker.lastTimeToFirstAudio ?? 0))
            self?.updateIcon()
            self?.testHooks?.speakingStarted(self?.speaker.lastTimeToFirstAudio ?? 0)
        }
        speaker.onFinish = { [weak self] in self?.updateIcon(); self?.testHooks?.speakingFinished() }
        speaker.onError = { [weak self] e in
            Log.write("speech failed: \(e)")
            self?.hud("Couldn't speak: \(e)")
        }

        registerHotkey(settings.hotkey, fallbackToDefault: true)
        loadEngine()

        if testHooks == nil && !SelectionCapture.isTrusted {
            // First run: explain, then show the system prompt.
            hud("ReadAloud needs Accessibility permission to read selected text.", seconds: 4)
            SelectionCapture.requestPermission()
        } else if testHooks == nil && !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            hud("ReadAloud is in the menu bar. Select text and press \(settings.hotkey.display).", seconds: 4)
        }
        testHooks?.launched(self)
    }

    var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }

    // MARK: Hotkey

    @discardableResult
    func registerHotkey(_ combo: KeyCombo, fallbackToDefault: Bool = false) -> Error? {
        // Register the new one before releasing the old, so a failure keeps the old one working.
        if let h = hotkey, h.combo == combo { return nil }
        do {
            let new = try GlobalHotkey(combo) { [weak self] in self?.hotkeyPressed() }
            hotkey?.unregister()
            hotkey = new
            Log.write("hotkey \(combo.display) registered")
            return nil
        } catch {
            Log.write("hotkey \(combo.display) failed: \(error)")
            if fallbackToDefault && hotkey == nil && combo != .default {
                registerHotkey(.default)
                hud("\(combo.display) is taken (\(error)). Using \(KeyCombo.default.display) instead.", seconds: 4)
            } else if hotkey == nil {
                hud("Shortcut \(combo.display) is unavailable: \(error). Pick another in Settings.", seconds: 5)
            }
            return error
        }
    }

    func hotkeyPressed() {
        Log.write("hotkey pressed (speaking: \(speaker.isSpeaking))")
        if speaker.isSpeaking { speaker.stop(); return }
        readSelection(fromHotkey: true)
    }

    @objc func readSelectionFromMenu() { readSelection(fromHotkey: false) }

    func readSelection(fromHotkey: Bool) {
        guard !capturing else { return }
        capturing = true
        let combo = fromHotkey ? settings.hotkey : nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t0 = Date()
            let result = Result { try SelectionCapture.capture(hotkey: combo) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.capturing = false
                switch result {
                case let .success(r):
                    Log.write(String(format: "captured %d chars from %@ via %@ in %.0f ms", r.text.count, r.app, r.method,
                                     Date().timeIntervalSince(t0) * 1000))
                    self.testHooks?.captured(r)
                    if self.testHooks?.suppressSpeech != true { self.speak(r.text) }
                case let .failure(e):
                    Log.write("capture: \(e)")
                    self.testHooks?.captureFailed(e)
                    if case SelectionCapture.Failure.noPermission = e {
                        SelectionCapture.requestPermission()
                    }
                    if self.testHooks?.suppressSpeech != true { self.hud("\(e)") }
                }
            }
        }
    }

    func speak(_ text: String) {
        if engineReady { speaker.speak(text) } else { pendingText = text; hud("Loading voice…", seconds: 1.5) }
    }

    @objc func stopSpeaking() { speaker.stop() }

    // MARK: Engine

    func loadEngine() {
        let s = settings
        let key = "\(s.voice.rawValue)/\(s.kokoroVoice)"
        if engineReady && key == engineKey {
            speaker.withEngine { $0.speed = s.speed }
            return
        }
        engineReady = false
        updateIcon()
        loadQueue.async { [weak self] in
            let t0 = Date()
            do {
                let engine = try ModelLocator.createEngine(s.voice, kokoroVoice: s.kokoroVoice, speed: s.speed)
                if let k = engine as? KokoroEngine { self?.kokoroVoices = k.voiceNames }
                _ = try? engine.synthesize("Ready.") // warm up so the first real sentence is fast
                Log.write(String(format: "loaded %@ in %.2fs", engine.name, Date().timeIntervalSince(t0)))
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.speaker.setEngine(engine)
                    self.engineKey = key
                    self.engineReady = true
                    self.updateIcon()
                    if let t = self.pendingText { self.pendingText = nil; self.speaker.speak(t) }
                    self.testHooks?.engineLoaded()
                }
            } catch {
                Log.write("could not load voice: \(error)")
                DispatchQueue.main.async {
                    self?.hud("Could not load the voice: \(error)", seconds: 6)
                    self?.testHooks?.engineFailed(error)
                }
            }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let read = NSMenuItem(title: "Read Selection", action: #selector(readSelectionFromMenu), keyEquivalent: "")
        let (key, mods) = settings.hotkey.menuKeyEquivalent
        read.keyEquivalent = key
        read.keyEquivalentModifierMask = mods
        read.target = self
        read.isEnabled = !speaker.isSpeaking
        menu.addItem(read)
        let stop = NSMenuItem(title: "Stop", action: #selector(stopSpeaking), keyEquivalent: "")
        stop.target = self
        stop.isEnabled = speaker.isSpeaking
        menu.addItem(stop)
        menu.addItem(.separator())

        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for v in VoiceKind.allCases {
            let i = NSMenuItem(title: v.label, action: #selector(chooseVoice(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = v.rawValue
            i.state = settings.voice == v ? .on : .off
            sub.addItem(i)
        }
        voiceItem.submenu = sub
        menu.addItem(voiceItem)
        if !engineReady {
            let l = NSMenuItem(title: "Loading voice…", action: nil, keyEquivalent: "")
            l.isEnabled = false
            menu.addItem(l)
        }
        if !SelectionCapture.isTrusted {
            let p = NSMenuItem(title: "Grant Accessibility Permission…", action: #selector(openAccessibility), keyEquivalent: "")
            p.target = self
            menu.addItem(p)
        }
        menu.addItem(.separator())
        for (title, sel, key) in [("Settings…", #selector(openSettings), ","), ("Open Log", #selector(openLog), ""),
                                  ("About ReadAloud", #selector(about), "")] as [(String, Selector, String)] {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.target = self
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit ReadAloud", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc func chooseVoice(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let v = VoiceKind(rawValue: raw), v != settings.voice else { return }
        settings.voice = v
        settings.save()
        loadEngine()
    }

    @objc func openAccessibility() {
        SelectionCapture.requestPermission()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func openLog() { NSWorkspace.shared.open(Log.url) }

    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: """
            Reads selected text aloud with on-device voices. Nothing leaves your Mac.
            Kokoro-82M (Apache-2.0), Piper (MIT), espeak-ng (GPL-3.0), ONNX Runtime \(ORTInfo.version) (MIT).
            Log: \(Log.url.path)
            """),
        ])
    }

    @objc func openSettings() {
        if let w = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let model = SettingsModel(settings, kokoroVoices: kokoroVoices)
        model.onRecordingChanged = { [weak self] recording in
            // Release our own hotkey while recording, so pressing it records it instead of reading.
            guard let self else { return }
            if recording { self.hotkey?.unregister(); self.hotkey = nil } else { self.registerHotkey(self.settings.hotkey) }
        }
        model.onSave = { [weak self] new, login in self?.apply(new, startAtLogin: login) }
        model.onTest = { [weak self] s in self?.testVoice(s) }
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        w.title = "ReadAloud Settings"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            model.cancelRecording()
            self?.settingsWindow = nil
        }
        settingsWindow = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Applies new settings; returns an error message or nil.
    func apply(_ new: Settings, startAtLogin: Bool) -> String? {
        if let err = registerHotkey(new.hotkey) { return "Shortcut not saved: \(err)" }
        settings = new
        settings.save()
        loadEngine()
        if startAtLogin != LoginItem.isEnabled {
            do { try LoginItem.set(startAtLogin) } catch { return "Saved, but login item failed: \(error.localizedDescription)" }
        }
        return nil
    }

    func testVoice(_ s: Settings) {
        let old = settings
        settings = s
        loadEngine()
        settings = old
        speak("This is how ReadAloud sounds at this speed.")
    }

    // MARK: Status icon and HUD

    func updateIcon() {
        let name = speaker.isSpeaking ? "speaker.wave.3.fill" : (engineReady ? "text.bubble" : "hourglass")
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "ReadAloud")
        img?.isTemplate = true
        statusItem?.button?.image = img
        statusItem?.button?.toolTip = speaker.isSpeaking
            ? "ReadAloud: speaking. Press \(settings.hotkey.display) to stop."
            : "ReadAloud: select text and press \(settings.hotkey.display)"
    }

    private var hudPanel: NSPanel?
    private var hudTimer: Timer?

    /// A small, non-activating message under the menu bar icon.
    func hud(_ message: String, seconds: Double = 2.5) {
        hudTimer?.invalidate()
        hudPanel?.orderOut(nil)
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 13)
        label.preferredMaxLayoutWidth = 320
        let size = label.fittingSize
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size.width + 28, height: size.height + 20),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let fx = NSVisualEffectView(frame: panel.contentView!.bounds)
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.autoresizingMask = [.width, .height]
        label.frame = NSRect(x: 14, y: 10, width: size.width, height: size.height)
        fx.addSubview(label)
        panel.contentView = fx
        if let button = statusItem?.button, let win = button.window {
            let r = win.convertToScreen(button.convert(button.bounds, to: nil))
            var x = r.midX - panel.frame.width / 2
            if let screen = win.screen { x = min(x, screen.visibleFrame.maxX - panel.frame.width - 8) }
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: r.minY - 6))
        } else {
            panel.center()
        }
        panel.orderFrontRegardless()
        hudPanel = panel
        hudTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.hudPanel?.orderOut(nil)
            self?.hudPanel = nil
        }
        Log.write("hud: \(message)")
    }
}
