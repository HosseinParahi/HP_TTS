# ReadAloud for macOS (planned)

Status: **planned.** A separate workstream will build this on HP's Mac mini (`fzmacmini`), working over
SSH from the Zenbook.

## Goal

The same experience as the Windows app: select text in any app, press a global hotkey, and hear it read
aloud with an on-device voice. Pressing the hotkey again stops it.

## Planned design

- **App:** a native Swift menu-bar app for Apple silicon (M-series). No Dock icon.
- **Hotkey:** a global shortcut, either Carbon `RegisterEventHotKey` or the `KeyboardShortcuts`
  package. The default should be the macOS equivalent of Ctrl+Alt+R (for example ⌃⌥R) and must be
  configurable.
- **Capturing the selection:**
  - First, the Accessibility API: `AXUIElementCopyAttributeValue(kAXSelectedTextAttribute)` on the
    focused element. This needs the Accessibility permission.
  - Fallback: save the pasteboard, simulate ⌘C, wait for the pasteboard's `changeCount` to change, read
    the text, then restore the pasteboard.
  - The same lessons from [docs/architecture.md](../docs/architecture.md) apply:
    - Wait for the hotkey's keys to be released before copying.
    - Chromium and Electron apps may not expose accessibility text.
    - Never send ⌘C to terminals' running programs; in Terminal and iTerm ⌘C copies, but check this.
    - Restore the user's clipboard.
- **TTS:** ONNX Runtime (CoreML or CPU execution provider) running the same Kokoro int8 and Piper models
  from [shared/models.json](../shared/models.json), with espeak-ng from the `macosx_11_0_arm64`
  espeakng-loader wheel listed there.
  - The tokenizer port must match [shared/kokoro/kokoro_reference.json](../shared/kokoro/kokoro_reference.json)
    exactly.
  - Check whether CoreML or the Apple Neural Engine actually helps; on Snapdragon the NPU didn't (see
    [bench/RESULTS.md](../bench/RESULTS.md)).
- **Streaming:** synthesize sentence by sentence and play through `AVAudioEngine`, with the next
  sentence synthesized while the current one plays.
- **Packaging:** a signed `.app` in a `.dmg`, released as tag `v1.0.0-macos-arm64`.
