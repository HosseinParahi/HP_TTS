import AppKit

// ReadAloud for macOS: a menu-bar app (no Dock icon) that reads the selected text aloud.
//
// Test modes (used by macos/scripts/*.sh; each writes a JSON report and quits):
//   ReadAloud --selftest [--voice kokoro|piper] [--report file.json]   load the voice, speak a paragraph
//   ReadAloud --e2e [--report file.json]                               hotkey -> capture -> speak -> stop,
//                                                                      in a window this test opens itself
//   ReadAloud --check-hotkey [--report file.json]                      conflict check on sample shortcuts

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// A main menu so ⌘C/⌘V/⌘A work in our own windows (Settings, test window) even without a Dock icon.
let mainMenu = NSMenu()
let appItem = NSMenuItem()
appItem.submenu = NSMenu()
appItem.submenu!.addItem(withTitle: "Quit ReadAloud", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
mainMenu.addItem(appItem)
let editItem = NSMenuItem()
let edit = NSMenu(title: "Edit")
edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = edit
mainMenu.addItem(editItem)
app.mainMenu = mainMenu

let delegate = AppDelegate()
if let mode = TestHooks.mode(from: CommandLine.arguments) {
    delegate.testHooks = TestHooks(mode: mode, arguments: CommandLine.arguments)
}
app.delegate = delegate
app.run()
