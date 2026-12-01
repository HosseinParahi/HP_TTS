# Architecture

ReadAloud has one job: you select text in any app, press a hotkey, and it reads the text aloud with an
on-device voice. Each platform builds this from the same three parts:

```
 hotkey ──► capture selected text ──► split into sentences ──► TTS (sentence N+1 while N plays) ──► audio out
```

The Windows app (`windows/`) is the reference implementation. This page describes it, along with the
lessons learned that every port needs to know.

## 1. Text to speech

- **Engine:** ONNX Runtime on the **CPU**. On the Snapdragon X NPU, QNN gave no real speed-up for these
  models. The NPU only ran each model's text encoder; the vocoder's output length depends on the input,
  so it fell back to the CPU. Using the NPU also added 3–4 s of load time and 200–400 MB of RAM. See
  [bench/RESULTS.md](../bench/RESULTS.md).
- **Voices:**
  - **Kokoro-82M int8** (`af_heart`) is the default. It runs about 4–5× faster than real time on the
    CPU.
  - **Piper** `en_US-lessac-medium` is the fast option, about 30× faster than real time.
  - Model files and checksums are listed in [shared/models.json](../shared/models.json).
- **Phonemes:** espeak-ng, loaded at runtime from `models/espeak-ng` (the library comes from the
  `espeakng-loader` wheel).
  - The Windows app ports the Python `phonemizer` (punctuation kept, stress marks on) and the
    `kokoro-onnx` tokenizer to C#.
  - It must produce exactly the tokens in
    [shared/kokoro/kokoro_reference.json](../shared/kokoro/kokoro_reference.json); run
    `ReadAloud.exe --parity` to check.
- **Kokoro details:**
  - Tokens are wrapped in `0` padding on both ends.
  - The voice-style row used is the token count minus one.
  - Leading and trailing silence is trimmed (librosa `trim`, 60 dB threshold).
  - Pauses: 0.25 s after a sentence, 0.1 s after a clause.
- **Streaming:**
  - The text is split into sentences, and the next sentence is synthesized while the current one plays
    (2 sentences are buffered ahead).
  - A long first sentence (over 60 characters) is also cut at its first clause break. With Kokoro that
    brings the first audio from about 1.4 s to about 0.85 s.

## 2. Hotkey

- The hotkey is registered with `RegisterHotKey` on a message-only window. The default is Ctrl+Alt+R,
  stored in `%APPDATA%\ReadAloud\settings.json`.
- **Changing the hotkey:** the new combination is registered *before* the old one is released, so if
  that fails the old one keeps working.
- **Checking a new hotkey:**
  - A live `RegisterHotKey` test catches combinations another app already holds.
  - A built-in list catches well-known Windows and app shortcuts.
  - Combinations without a modifier, or with only Shift, are rejected.
  - Overlaps with PowerToys Keyboard Manager remaps are flagged.
- **Recording a new hotkey:** while the Settings window records one, a low-level keyboard hook runs.
  Without it, a combination that another app holds can't be recorded at all, because that app gets the
  keystroke first.

## 3. Capturing the selection: the hard part

There's no API that works in every app. The order of methods depends on the app in front, identified by
its window class and process:

| App group | Order |
|---|---|
| Chromium / Electron / Firefox / Office (`Chrome_WidgetWin_*`, `MozillaWindowClass`, `OpusApp`, …) | Ctrl+C → Ctrl+Insert → UI Automation |
| Terminals (Windows Terminal, conhost, Tabby…) | UI Automation → Ctrl+Insert (**never Ctrl+C**) |
| Everything else (Notepad, Explorer, WinUI/WPF/Win32) | UI Automation → Ctrl+C → `WM_COPY` → Ctrl+Insert |

How the clipboard path works:
1. Save the current clipboard, every format.
2. Wait until the hotkey's keys are physically released, both the modifiers and the main key (up to
   2 s). If any are still held after that, send key-up events for them.
3. Send the copy keystroke as paced scan-code events.
4. Poll `GetClipboardSequenceNumber` for up to 800 ms to see when the copy lands.
5. Read the text.
6. Restore the saved clipboard, marked with `ExcludeClipboardContentFromMonitorProcessing` so the restore
   isn't added to Win+V history again.

### Lessons learned (apply them on every platform)

1. **Clipboard ownership can deadlock the next copy.** Restoring the clipboard makes the thread that did
   it the clipboard *owner*. Before the next app can write to the clipboard, Windows sends that owner a
   message and waits for it to be handled. If the owner is the app's busy UI thread, which is itself
   polling for the copy, the copy never lands. This was the "works once, then 'no text'" bug in
   Chrome, Edge and VS Code. **Fix:** do every clipboard step on a short-lived thread, so ownership ends
   when the thread exits.
2. **Chromium and Electron hide text from UI Automation** unless they detect a screen reader, so
   `TextPattern` returns nothing. The clipboard path must be the default there. Once something has
   queried UI Automation, Chromium does start exposing text, but don't rely on that.
3. **Terminals:** Ctrl+C interrupts the running program, so use UI Automation or Ctrl+Insert instead.
   *Any* key press, even an unassigned virtual key, clears a terminal's selection. Windows Terminal also
   ignores UI Automation `Select()`.
4. **Alt and menu bars.** Releasing the hotkey's Alt key on its own activates the app's menu bar: Notepad
   moves UI Automation focus to a `MenuBarItem`. Sending an unassigned key (VK 0xE8) while Alt is still
   down prevents that, but don't send it to terminals (see 3). Also, read UI Automation from the
   foreground thread's focused window (`GetGUIThreadInfo`), not just `AutomationElement.FocusedElement`.
5. **Simulated key bursts get reordered.** Low-level keyboard hooks, such as PowerToys Keyboard Manager
   and dictation tools like Wispr Flow, can reorder a burst of `SendInput` events. Send one event at a
   time with about 15 ms between them, as scan codes.
6. **Elevated windows (UIPI).** A non-elevated app can't send keys to, or read UI Automation from, an
   administrator window. Compare process integrity levels and say so clearly, instead of reporting
   "no text selected".
7. **Test harness safety.** Test scripts must only send keys after confirming that their own test window
   is in front (checked by window handle), and must only close processes they started (by process ID).
   An empty variable in a "kill processes whose command line contains X" filter once matched almost
   every process. See the rules in [CLAUDE.md](../CLAUDE.md).

## 4. Testing

The automated test levels are unit tests (xUnit), tokenizer parity, a synthesis self-test (time to
first audio), and full end-to-end tests: the hotkey, the Settings window, the installer, and
`app-capture-test.ps1`. That last one selects text in real apps and presses the real hotkey. See
[windows/README.md](../windows/README.md#tests) and
[windows/capture-results.md](../windows/capture-results.md).

### Packaging lesson: the Visual C++ runtime

`onnxruntime.dll` and `espeak-ng.dll` need Microsoft's Visual C++ runtime (`msvcp140.dll`,
`vcruntime140.dll`, `vcruntime140_1.dll`). The self-contained .NET publish doesn't include it, and a clean
Windows PC may not have it, so 1.1.0 failed there with "Unable to load DLL espeak-ng.dll (0x8007007E)".
The dev machine had the runtime installed, which hid the problem. Since 1.1.1 `build-installer.ps1`
bundles it twice: next to `ReadAloud.exe` (for `onnxruntime.dll`) and next to `espeak-ng.dll`, because a
DLL loaded by absolute path (`NativeLibrary.Load`) resolves its own dependencies from its folder and
System32, not from the exe's folder. To check a build, list the process's loaded modules: none of these
DLLs should come from System32.
