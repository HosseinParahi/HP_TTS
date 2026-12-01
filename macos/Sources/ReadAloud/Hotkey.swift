import AppKit
import Carbon.HIToolbox

/// A key plus Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
struct KeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let `default` = KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(controlKey | optionKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.modifierMask
    }

    static let modifierMask = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: Self.carbon(event.modifierFlags))
    }

    static func carbon(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    static func carbon(_ f: CGEventFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.maskCommand) { m |= UInt32(cmdKey) }
        if f.contains(.maskAlternate) { m |= UInt32(optionKey) }
        if f.contains(.maskControl) { m |= UInt32(controlKey) }
        if f.contains(.maskShift) { m |= UInt32(shiftKey) }
        return m
    }

    var cgFlags: CGEventFlags {
        var f: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.maskCommand) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.maskAlternate) }
        if modifiers & UInt32(controlKey) != 0 { f.insert(.maskControl) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.maskShift) }
        return f
    }

    var isModifierKey: Bool {
        [kVK_Command, kVK_RightCommand, kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl,
         kVK_Shift, kVK_RightShift, kVK_CapsLock, kVK_Function].contains(Int(keyCode))
    }

    /// e.g. "⌃⌥R", in the order macOS menus use.
    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Key equivalent string + mask for showing the hotkey in an NSMenu.
    var menuKeyEquivalent: (String, NSEvent.ModifierFlags) {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        let name = Self.keyName(keyCode)
        return (name.count == 1 ? name.lowercased() : "", f)
    }

    static func keyName(_ code: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
            kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
            kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
        ]
        if let s = special[Int(code)] { return s }
        // Ask the current keyboard layout what character this key types.
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let rc = data.withUnsafeBytes { raw -> OSStatus in
                UCKeyTranslate(raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code),
                               UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
            }
            if rc == noErr, len > 0 {
                let s = String(utf16CodeUnits: chars, count: len).uppercased()
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
            }
        }
        return "Key \(code)"
    }
}

/// A system-wide hotkey via Carbon RegisterEventHotKey (no Accessibility permission needed).
final class GlobalHotkey {
    private static var handlerInstalled = false
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1

    private var ref: EventHotKeyRef?
    private let id: UInt32
    let combo: KeyCombo

    /// Registers exclusively; throws if another app (or this one) already holds the combination.
    init(_ combo: KeyCombo, action: @escaping () -> Void) throws {
        Self.installHandler()
        self.combo = combo
        id = Self.nextID
        Self.nextID += 1
        var r: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers,
                                         EventHotKeyID(signature: OSType(0x5244_414C) /* 'RDAL' */, id: id),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &r)
        guard status == noErr, let r else { throw HotkeyError.registrationFailed(status) }
        ref = r
        Self.actions[id] = action
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    deinit { unregister() }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if let action = GlobalHotkey.actions[hk.id] { DispatchQueue.main.async(execute: action) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

enum HotkeyError: Error, CustomStringConvertible {
    case registrationFailed(OSStatus)
    var description: String {
        switch self {
        case let .registrationFailed(s):
            return s == OSStatus(eventHotKeyExistsErr)
                ? "another app is already using this shortcut"
                : "macOS refused the shortcut (error \(s))"
        }
    }
}

/// Checks a candidate hotkey before it is saved.
enum HotkeyConflicts {
    enum Severity: Int, Comparable {
        case ok, warning, error
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    struct Finding {
        let severity: Severity
        let message: String
    }

    /// - Parameter current: the hotkey this app holds now (skipped in the live registration test).
    static func check(_ c: KeyCombo, current: KeyCombo?) -> [Finding] {
        var out: [Finding] = []
        let m = c.modifiers
        if c.isModifierKey {
            return [Finding(severity: .error, message: "Add a key, not only modifiers.")]
        }
        if m == 0 || m == UInt32(shiftKey) {
            out.append(Finding(severity: .error, message: "Use at least one of ⌘, ⌥ or ⌃; without them the shortcut would fire while you type."))
        }
        if let sys = systemShortcut(c) {
            out.append(Finding(severity: .error, message: "macOS uses \(c.display) for \(sys). Turn it off in System Settings → Keyboard → Keyboard Shortcuts, or pick another."))
        }
        if let known = wellKnown[c] {
            out.append(Finding(severity: .warning, message: "\(c.display) is the usual shortcut for \(known) in many apps; ReadAloud would take it over everywhere."))
        }
        if c != current, out.allSatisfy({ $0.severity < .error }) {
            // Live test: try to register it exclusively, then release it again.
            do { try GlobalHotkey(c, action: {}).unregister() } catch {
                out.append(Finding(severity: .error, message: "Can't use \(c.display): \(error)."))
            }
        }
        return out
    }

    /// Enabled macOS symbolic hotkeys (Spotlight, Mission Control, screenshots, input sources...).
    static func systemShortcut(_ c: KeyCombo) -> String? {
        var arr: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&arr) == noErr, let list = arr?.takeRetainedValue() as? [[String: Any]] else { return nil }
        for hk in list {
            guard (hk[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
                  let code = (hk[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let mods = (hk[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { continue }
            if code == c.keyCode && (mods & KeyCombo.modifierMask) == c.modifiers { return "a system shortcut" }
        }
        if let name = reservedSystem[c] { return name }
        return nil
    }

    private static func k(_ code: Int, _ mods: Int) -> KeyCombo { KeyCombo(keyCode: UInt32(code), modifiers: UInt32(mods)) }

    /// Shortcuts the system handles itself that are not in the symbolic hotkey list.
    static let reservedSystem: [KeyCombo: String] = [
        k(kVK_Tab, cmdKey): "switching apps",
        k(kVK_ANSI_Q, cmdKey): "Quit",
        k(kVK_ANSI_Q, cmdKey | controlKey): "Lock Screen",
        k(kVK_Escape, cmdKey | optionKey): "Force Quit",
        k(kVK_Space, cmdKey): "Spotlight",
        k(kVK_ANSI_H, cmdKey): "Hide",
        k(kVK_ANSI_M, cmdKey): "Minimize",
        k(kVK_ANSI_Grave, cmdKey): "cycling windows",
    ]

    /// Common app shortcuts: allowed, but warned about.
    static let wellKnown: [KeyCombo: String] = [
        k(kVK_ANSI_C, cmdKey): "Copy", k(kVK_ANSI_V, cmdKey): "Paste", k(kVK_ANSI_X, cmdKey): "Cut",
        k(kVK_ANSI_Z, cmdKey): "Undo", k(kVK_ANSI_Z, cmdKey | shiftKey): "Redo", k(kVK_ANSI_A, cmdKey): "Select All",
        k(kVK_ANSI_S, cmdKey): "Save", k(kVK_ANSI_O, cmdKey): "Open", k(kVK_ANSI_N, cmdKey): "New",
        k(kVK_ANSI_W, cmdKey): "Close", k(kVK_ANSI_P, cmdKey): "Print", k(kVK_ANSI_F, cmdKey): "Find",
        k(kVK_ANSI_T, cmdKey): "New Tab", k(kVK_ANSI_R, cmdKey): "Reload", k(kVK_ANSI_L, cmdKey): "the address bar",
        k(kVK_ANSI_B, cmdKey): "Bold", k(kVK_ANSI_I, cmdKey): "Italic", k(kVK_ANSI_U, cmdKey): "Underline",
        k(kVK_ANSI_Comma, cmdKey): "Settings", k(kVK_ANSI_G, cmdKey): "Find Next", k(kVK_ANSI_E, cmdKey): "Use Selection for Find",
        k(kVK_ANSI_K, cmdKey): "Insert Link", k(kVK_ANSI_D, cmdKey): "Duplicate / Bookmark", k(kVK_ANSI_J, cmdKey): "Jump to Selection",
        k(kVK_ANSI_S, cmdKey | shiftKey): "Save As", k(kVK_ANSI_T, cmdKey | shiftKey): "Reopen Closed Tab",
        k(kVK_ANSI_N, cmdKey | shiftKey): "New Folder / Window", k(kVK_ANSI_C, cmdKey | optionKey): "Copy Style",
        k(kVK_ANSI_V, cmdKey | optionKey | shiftKey): "Paste and Match Style", k(kVK_ANSI_I, cmdKey | optionKey): "Developer Tools / Inspector",
        k(kVK_ANSI_F, cmdKey | controlKey): "Full Screen", k(kVK_Space, controlKey): "Select Input Source",
        k(kVK_ANSI_D, cmdKey | controlKey): "Look Up", k(kVK_ANSI_C, controlKey): "Interrupt (in terminals)",
    ]
}
