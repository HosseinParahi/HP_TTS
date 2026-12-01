# HP_TTS: notes for coding agents

## Goal

ReadAloud: select text in **any** app, press a global hotkey (default Ctrl+Alt+R), and hear it read
aloud with on-device voices: Kokoro-82M int8 by default, Piper as the fast option. Nothing goes to the
cloud. One product, built natively per platform.

## Layout

| Folder | What goes there |
|---|---|
| `windows/` | The Windows app: one C# .NET 8 codebase for arm64 and x64. `src/` (ReadAloud tray app + ReadAloud.Core TTS library), `tests/` (xUnit), `installer/` (zip installer scripts + Inno Setup `.iss`), `scripts/` (fetch models, build installer, end-to-end tests), `capture-results.md`. Never copy code into a separate x64 folder: use `-Arch x64` / `-r win-x64`. |
| `macos/` | The macOS app: Swift package (`ReadAloudCore` TTS library, `ReadAloud` menu-bar app, `readaloud-cli`), `scripts/` (fetch-deps, build-app, test-app), `bench/` (ONNX CPU vs Core ML). Built on HP's Mac mini. |
| `shared/` | **Source of truth** for anything that isn't OS-specific: `models.json` (model URLs, sizes, SHA-256s, espeak-ng wheel per OS/arch), `texts.json` (test texts), `kokoro/` (vocabulary, parity reference, voice list). |
| `bench/` | The NPU vs CPU benchmark (Python). Keep it as is. |
| `docs/` | `architecture.md` (how capture, the hotkey and TTS work, plus lessons learned), `platforms.md` (status), `releasing.md`. |
| `models/` | Downloaded models (gitignored). **Never commit models.** |

## Build and test

### Windows (on the Zenbook, Windows 11 ARM64)

The .NET 8 SDK is a per-user install in `%LOCALAPPDATA%\Microsoft\dotnet`. Set
`$env:DOTNET_ROOT` to that path before running dev builds.

```powershell
cd windows
.\scripts\fetch-models.ps1 -CopyFrom ..\bench\models     # models -> <repo>\models (reads shared\models.json)
dotnet build ReadAloud.sln -c Release
dotnet test tests -c Release                              # unit tests
$exe = "src\ReadAloud\bin\Release\net8.0-windows\win-arm64\ReadAloud.exe"
& $exe --parity                                           # tokens must match shared\kokoro\kokoro_reference.json
& $exe --selftest --voice kokoro                          # synthesis + time to first audio
& $exe --capture-test                                     # Notepad, UIA + clipboard
.\scripts\e2e-hotkey-test.ps1
.\scripts\e2e-settings-test.ps1
.\scripts\app-capture-test.ps1 -Fresh                     # real apps; writes windows\capture-results.md
.\scripts\build-installer.ps1 -Arch arm64                 # -> windows\dist\
.\scripts\test-installer.ps1
```

### macOS

Work happens on HP's Mac mini over SSH from the Zenbook: `ssh fzmacmini` (if Tailscale is down, the LAN
address works: `ssh -o HostName=192.168.0.153 -o HostKeyAlias=firoozs-mac-mini-1.tail94dae0.ts.net fzmacmini`).
The clone is `~/Github/Personal/HP_TTS`. Homebrew is not on the non-login PATH; nothing here needs it.

```bash
cd macos
scripts/fetch-deps.sh                        # models -> ../models, ONNX Runtime + espeak-ng -> vendor/
swift test                                   # unit tests incl. tokenizer parity
.build/debug/readaloud-cli parity            # 10/10 vs shared/kokoro/kokoro_reference.json
scripts/build-app.sh                         # -> dist/ReadAloud.app + .dmg
scripts/test-app.sh [--no-sound] [--e2e]     # app test modes, throwaway settings folder
```

Over SSH the keychain is locked, so `build-app.sh` signs ad-hoc and every rebuild needs Accessibility
granted again. Launch GUI test runs with `open` (as `test-app.sh` does), never by executing the binary
directly, so macOS attributes permissions to ReadAloud. See `macos/README.md`.

## Rules (must follow)

1. **Never close, kill, restart or send keys to Claude, Claude Code, `claude.exe`, `node`, or any
   terminal window** when testing. They run the agent sessions. Only touch processes your test started,
   matched **by process ID**, never by name or command-line substring. Before every simulated key press,
   check that the foreground window is the exact test window you opened (by window handle and process).
2. **Only close test windows you opened.** Record the window handle when it appears (compare against a
   snapshot of existing windows) and close only that handle.
3. **Mac work happens on HP's Mac mini (`fzmacmini`) over SSH from the Zenbook.**
4. **Never touch the unrelated `SOS_Office_Smart_AC_ESP32` project** or any folder outside this repo.
5. **Leave HP's clipboard and settings as you found them.** Save and restore the clipboard around tests,
   and back up and restore `%APPDATA%\ReadAloud\settings.json`. Don't leave a test build registered in
   the HKCU `Run` key; reinstall the release build if a test changed it.
6. **Models are never committed.** They live in `models/` (gitignored) and are described in
   `shared/models.json`.
7. **`shared/` is the source of truth** for test texts, the tokenizer reference and model checksums.
   Platforms read from it; don't fork copies.

Also:
- Nothing that needs admin rights or a UAC prompt. HP is often away, and a pending UAC prompt blocks
  input.
- Read [docs/architecture.md](docs/architecture.md) before changing text capture. Every rule there came
  from a real bug.
