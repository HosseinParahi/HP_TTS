import AppKit
import Carbon.HIToolbox
import ReadAloudCore
import SwiftUI

/// State behind the Settings window. Changes apply when the user presses Save.
final class SettingsModel: ObservableObject {
    @Published var hotkey: KeyCombo
    @Published var voice: VoiceKind
    @Published var kokoroVoice: String
    @Published var speed: Double
    @Published var startAtLogin: Bool
    @Published var recording = false
    @Published var findings: [HotkeyConflicts.Finding] = []
    @Published var accessibility = SelectionCapture.isTrusted
    @Published var status = ""
    let kokoroVoices: [String]
    let currentHotkey: KeyCombo

    var onSave: ((Settings, Bool) -> String?)?   // returns an error message, or nil
    var onTest: ((Settings) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    private let recorder = HotkeyRecorder()

    init(_ s: Settings, kokoroVoices: [String]) {
        hotkey = s.hotkey
        currentHotkey = s.hotkey
        voice = s.voice
        kokoroVoice = s.kokoroVoice
        speed = Double(s.speed)
        startAtLogin = LoginItem.isEnabled
        self.kokoroVoices = kokoroVoices.isEmpty ? [s.kokoroVoice] : kokoroVoices
        findings = HotkeyConflicts.check(s.hotkey, current: s.hotkey)
    }

    var settings: Settings {
        Settings(hotkey: hotkey, voice: voice, kokoroVoice: kokoroVoice, speed: Float(speed))
    }

    var worst: HotkeyConflicts.Severity { findings.map(\.severity).max() ?? .ok }

    func startRecording() {
        recording = true
        status = ""
        onRecordingChanged?(true)
        recorder.start { [weak self] combo in
            guard let self else { return }
            if let combo {
                hotkey = combo
                findings = HotkeyConflicts.check(combo, current: currentHotkey)
            }
            recording = false
            onRecordingChanged?(false)
        }
    }

    func cancelRecording() { recorder.stop(); recording = false; onRecordingChanged?(false) }

    func save() {
        if worst == .error { status = "Pick a different shortcut first."; return }
        status = onSave?(settings, startAtLogin) ?? "Saved."
    }
}

/// Records the next key combination. Uses an event tap when Accessibility is granted, so a
/// combination another app already holds can still be recorded (and then flagged); otherwise a
/// local key monitor. Esc cancels.
final class HotkeyRecorder {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitor: Any?
    private var done: ((KeyCombo?) -> Void)?

    func start(_ done: @escaping (KeyCombo?) -> Void) {
        stop()
        self.done = done
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        if SelectionCapture.isTrusted,
           let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: { _, type, event, ctx in
                                         guard type == .keyDown, let ctx else { return Unmanaged.passUnretained(event) }
                                         let r = Unmanaged<HotkeyRecorder>.fromOpaque(ctx).takeUnretainedValue()
                                         let code = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
                                         let combo = KeyCombo(keyCode: code, modifiers: KeyCombo.carbon(event.flags))
                                         DispatchQueue.main.async { r.finish(code == UInt32(kVK_Escape) && combo.modifiers == 0 ? nil : combo) }
                                         return nil // swallow it while recording
                                     }, userInfo: me) {
            tap = t
            source = CFMachPortCreateRunLoopSource(nil, t, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
        } else {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                let combo = KeyCombo(event: e)
                self?.finish(e.keyCode == UInt16(kVK_Escape) && combo.modifiers == 0 ? nil : combo)
                return nil
            }
        }
    }

    private func finish(_ combo: KeyCombo?) {
        let d = done
        stop()
        d?(combo)
    }

    func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let m = monitor { NSEvent.removeMonitor(m) }
        tap = nil; source = nil; monitor = nil; done = nil
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Shortcut") {
                HStack {
                    Text("Read selection / stop")
                    Spacer()
                    Text(model.recording ? "Type a shortcut… (Esc cancels)" : model.hotkey.display)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
                        .accessibilityIdentifier("hotkeyDisplay")
                    Button(model.recording ? "Cancel" : "Change…") {
                        model.recording ? model.cancelRecording() : model.startRecording()
                    }
                    .accessibilityIdentifier("changeHotkey")
                }
                if model.findings.isEmpty {
                    Label("Available", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    ForEach(Array(model.findings.enumerated()), id: \.offset) { _, f in
                        Label(f.message, systemImage: f.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(f.severity == .error ? Color.red : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Section("Voice") {
                Picker("Voice", selection: $model.voice) {
                    ForEach(VoiceKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if model.voice == .kokoro {
                    Picker("Kokoro voice", selection: $model.kokoroVoice) {
                        ForEach(model.kokoroVoices, id: \.self) { Text($0).tag($0) }
                    }
                }
                HStack {
                    Text("Speed")
                    Slider(value: $model.speed, in: 0.5...2.0, step: 0.05)
                    Text(String(format: "%.2f×", model.speed)).monospacedDigit().frame(width: 52, alignment: .trailing)
                }
                Button("Test voice") { model.onTest?(model.settings) }
            }
            Section("General") {
                Toggle("Start ReadAloud when you log in", isOn: $model.startAtLogin)
                HStack {
                    if model.accessibility {
                        Label("Accessibility permission granted", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
                    } else {
                        Label("Accessibility permission needed to read selected text", systemImage: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open System Settings") {
                            SelectionCapture.requestPermission()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
            }
            HStack {
                Text(model.status).foregroundStyle(.secondary)
                Spacer()
                Button("Save") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.worst == .error || model.recording)
                    .accessibilityIdentifier("save")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            model.accessibility = SelectionCapture.isTrusted
        }
    }
}
