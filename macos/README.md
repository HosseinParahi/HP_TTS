# ReadAloud for macOS (Apple silicon)

Select text in any app, press **⌃⌥R** (Control-Option-R), and ReadAloud reads it aloud. Press it again
to stop. Everything runs on your Mac: nothing is sent to the cloud.

- **App:** native Swift menu-bar app (AppKit + a SwiftUI Settings window). No Dock icon.
- **Voices:** Kokoro-82M int8 (default, natural) and Piper `en_US-lessac-medium` (fast), the same models
  as the Windows app, run with ONNX Runtime on the CPU. Kokoro is about 10× faster than real time on an
  M4 and starts speaking in about 0.4 s; Piper is about 50× faster and starts in about 0.1 s.
  Core ML / Neural Engine was benchmarked and doesn't help: see [bench/RESULTS.md](bench/RESULTS.md).
- **Phonemes:** espeak-ng 1.52 (the same build as Windows and Python `kokoro-onnx`) plus a Swift port of
  the `phonemizer` + Kokoro tokenizer. Tokens match
  [shared/kokoro/kokoro_reference.json](../shared/kokoro/kokoro_reference.json) exactly.

## Install

1. Open `ReadAloud-1.0.0-macos-arm64.dmg` and drag **ReadAloud** to **Applications**.
2. Open ReadAloud. A speech-bubble icon appears in the menu bar.
3. macOS asks you to allow ReadAloud under **System Settings → Privacy & Security → Accessibility**.
   Turn it on. ReadAloud needs it to read the selected text and, in browsers and Electron apps, to press
   ⌘C for you.
4. Select text anywhere and press **⌃⌥R**.

The build is signed for development, not notarized. If macOS says it can't check the app, right-click
ReadAloud in Applications and choose **Open** once.

Menu-bar menu: **Read Selection**, **Stop**, **Voice** (Kokoro or Piper), **Settings…**, **Open Log**,
**About**, **Quit**. While it's speaking the icon becomes a speaker.

### Settings

- **Shortcut:** click **Change…** and press the new combination. ReadAloud checks it before you can save:
  - combinations without ⌘, ⌥ or ⌃ are refused, because they'd fire while you type;
  - macOS's own shortcuts (Spotlight, screenshots, Mission Control, input sources and the rest of
    System Settings → Keyboard Shortcuts) are refused;
  - a combination another app has already registered is refused (live test);
  - common app shortcuts such as ⌘C or ⌘S are allowed with a warning.

  The new shortcut is registered before the old one is released, so a failure keeps the old one working.
- **Voice**, **Kokoro voice** (54 voices) and **Speed** (0.5–2×), with **Test voice**.
- **Start ReadAloud when you log in** (a macOS Login Item).

Settings are in `~/Library/Application Support/ReadAloud/settings.json`; the log is
`~/Library/Logs/ReadAloud/ReadAloud.log`.

**Uninstall:** quit ReadAloud, drag it from Applications to the Trash, and delete the two folders above.
Remove it from System Settings → Accessibility too.

## How selected text is captured

Same rules as Windows ([docs/architecture.md](../docs/architecture.md), section 3):

| App | Order |
|---|---|
| Chromium/Electron/Firefox (Chrome, Edge, Brave, Arc, Firefox, VS Code, Slack, Obsidian, Claude, …; also any app bundling Electron or CEF) | ⌘C → Accessibility |
| Everything else (TextEdit, Safari, Notes, Mail, Preview PDFs, Terminal, iTerm, …) | Accessibility (`AXSelectedText`, then the selected range) → ⌘C |

The ⌘C path waits until the hotkey's keys are physically released, saves every pasteboard item, sends
⌘C one event at a time from a private event source, waits up to 0.8 s for the pasteboard to change, reads
the text and restores the pasteboard. The restored items carry `org.nspasteboard.TransientType` so
clipboard managers don't record them again. If nothing was selected the pasteboard is never touched.
In macOS terminals ⌘C copies (⌃C is the interrupt), so the fallback is safe there. If the front app is in
secure input mode (a password field), ReadAloud says so instead of "no text".

## Build (on the Mac mini)

Needs Xcode (Swift 5.10+) on Apple silicon, macOS 14 or later.

```bash
cd macos
scripts/fetch-deps.sh          # models -> ../models, ONNX Runtime + espeak-ng -> vendor/ (SHA-256 checked)
swift build -c release
swift test                     # parity, synthesis, sentence splitting, hotkey rules, settings
scripts/build-app.sh           # -> dist/ReadAloud.app and dist/ReadAloud-1.0.0-macos-arm64.dmg
```

`fetch-deps.sh` reads model URLs and hashes from [shared/models.json](../shared/models.json). ONNX Runtime
1.32.0 comes from the official `Microsoft.ML.OnnxRuntime` NuGet package (osx-arm64), espeak-ng from the
`espeakng-loader` 0.2.4 wheel listed in `shared/models.json`. Neither is committed.

`build-app.sh` signs with the first Apple Development / Developer ID identity in the keychain. Over SSH
the login keychain is locked, so it falls back to ad-hoc signing; then macOS treats every rebuild as a
new app and Accessibility has to be granted again. Run it once from a local Terminal (or
`security unlock-keychain` first) to get a stable signature.

### Layout

```
macos/
  Package.swift
  Sources/
    ReadAloudCore/    TTS: ONNX Runtime wrapper, espeak-ng phonemizer, Kokoro + Piper engines, text splitter
    ReadAloud/        the app: menu bar, Carbon hotkey + conflict check, selection capture, AVAudioEngine
                      streaming, Settings window, test modes
    ReadAloudCLI/     readaloud-cli: parity / synth / bench
    COnnxRuntime/, CEspeak/   C module maps for the native libraries
  Tests/              XCTest
  scripts/            fetch-deps.sh, build-app.sh, test-app.sh
  bench/              mac_bench.py (ONNX CPU vs Core ML) and RESULTS.md
```

## Tests

| Level | Command | What it checks |
|---|---|---|
| Unit | `swift test` | tokenizer parity, both voices synthesize, sentence splitting, phoneme batching, hotkey rules, settings |
| Parity | `.build/release/readaloud-cli parity` | 10/10 sentences match `shared/kokoro/kokoro_reference.json` |
| Speed | `.build/release/readaloud-cli bench --voice kokoro` | time to first audio, RTF, memory |
| App | `scripts/test-app.sh` | runs the built `.app` in its test modes (below) |

`test-app.sh` uses a temporary settings folder, so HP's settings are never touched, and runs:

- `--check-hotkey`: conflict check on sample shortcuts, including one held by a second ReadAloud
  instance (`--hold-hotkey`), which must be reported as taken by another app.
- `--selftest` for Kokoro and Piper: loads the voice and speaks a paragraph through `AVAudioEngine`;
  reports time to first audio. (This plays sound.)
- `--e2e` (needs Accessibility granted to the built app): opens its own test window, selects a
  sentence, sends the real hotkey through the system, checks the captured text, waits for speech, sends
  the hotkey again to stop, then checks the ⌘C path and that the pasteboard is unchanged. It sends keys
  only while its own window is frontmost and key.

Results from 2026-12-01 (Mac mini M4, macOS 27.3): unit tests 6/6, parity 10/10, hotkey checks as
expected (⌘Space, ⇧⌘3, R, ⇧R refused; ⌘C warned; a shortcut held by another app refused), self-test
first audio Kokoro 0.39 s, Piper 0.12 s.
