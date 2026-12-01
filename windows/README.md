# ReadAloud for Windows

Part of [HP_TTS](../README.md). Commands below run from this `windows\` folder unless noted.
Architecture and lessons learned: [docs/architecture.md](../docs/architecture.md).

ReadAloud is a small Windows tray app. Select text in any app, press **Ctrl+Alt+R**, and it reads the
text aloud. Press the hotkey again to stop. All speech is generated on your own computer: nothing is
sent to the cloud.

- **Voices:**
  - **Kokoro-82M** (int8, voice `af_heart`) is the default. It sounds natural and runs about
    4× faster than real time on a Snapdragon X CPU.
  - **Piper** `en_US-lessac-medium` is a "fast" voice: about 30× faster than real time, with
    about 0.1 s to the first audio.
  - You switch voices from the tray menu.
- **Runtime:** C# / .NET 8, WinForms. It's built for **win-arm64** and uses ONNX Runtime on the
  CPU. In the benchmark the NPU gave no benefit; see [bench/RESULTS.md](../bench/RESULTS.md).
- **Phonemes:** espeak-ng, called directly from C# via P/Invoke. This is a C# port of the
  `phonemizer` + `kokoro-onnx` tokenizer, and its tokens match the Python output exactly on the
  parity set. There's no Python at runtime.

## Install

You need Windows 11 on ARM64 (Snapdragon). No admin rights are needed and nothing is downloaded during
install: the voice models and the .NET runtime are included.

### setup.exe (recommended)

1. Download `ReadAloud-Setup-1.1.0-win-arm64.exe` (189 MB) from the
   [v1.1.0-win-arm64 release](https://github.com/HosseinParahi/HP_TTS/releases/tag/v1.1.0-win-arm64)
   and run it.
   - The installer isn't code-signed yet, so Windows SmartScreen may say "Windows protected your PC".
     Click **More info → Run anyway**.
2. It installs just for you, in `%LOCALAPPDATA%\Programs\ReadAloud` (about 410 MB), and adds a
   **ReadAloud** Start menu shortcut. Optionally tick **Start ReadAloud when I sign in to Windows**.
3. On the last page, leave **Start ReadAloud now** ticked. A tray tip explains the hotkey.
4. Select text in any app and press **Ctrl+Alt+R**. Press it again to stop. Right-click the tray
   icon for **Settings…**, **Voice**, **About ReadAloud…** and **Open log**.

While ReadAloud is speaking, the tray icon turns green and its tooltip says how to stop.

**Uninstall:** Windows **Settings → Apps → Installed apps → ReadAloud → Uninstall**. This removes:

- the app
- the Start menu shortcut
- the start-at-sign-in entry

It then asks whether to remove your settings and log in `%APPDATA%\ReadAloud` too.

**Unattended install:**

```powershell
ReadAloud-Setup-1.1.0-win-arm64.exe /VERYSILENT /CURRENTUSER /TASKS=startup   # omit /TASKS to skip start at sign-in
"$env:LOCALAPPDATA\Programs\ReadAloud\unins000.exe" /VERYSILENT /REMOVESETTINGS=1
```

### Zip (alternative)

1. Download `ReadAloud-1.1.0-win-arm64.zip` (225 MB) from the same release.
2. Extract it and double-click **Install.cmd**. It asks about start at sign-in, then starts
   ReadAloud.
3. To uninstall, use Settings → Apps, or run `Uninstall.cmd` in the install folder. To keep your
   settings, run `Uninstall.ps1 -KeepSettings` instead.

Options, if you run `Install.ps1` from PowerShell:

```powershell
.\Install.ps1 -StartWithWindows                                  # opt in without being asked
.\Install.ps1 -Quiet -NoLaunch -InstallDir D:\Apps\ReadAloud     # unattended, custom folder
```

To build both installers yourself, see [docs/releasing.md](../docs/releasing.md).

## Build

You need the .NET 8 SDK for ARM64. Either of these installs it:

```powershell
winget install Microsoft.DotNet.SDK.8 --architecture arm64
```

The winget install needs admin. Without admin, use a per-user install:

```powershell
& ([scriptblock]::Create((iwr https://dot.net/v1/dotnet-install.ps1 -UseBasicParsing))) -Channel 8.0 -Architecture arm64
```

Then build:

```powershell
dotnet build ReadAloud.sln -c Release
```

Or make a self-contained folder that needs no installed .NET runtime:

```powershell
dotnet publish src\ReadAloud\ReadAloud.csproj -c Release -r win-arm64 --self-contained true -o publish
```

The projects default to `win-arm64`. For Intel/AMD PCs pass `-r win-x64` here, or `-Arch x64` to the
scripts. The x64 build is not tested yet; see [docs/platforms.md](../docs/platforms.md).

```powershell
.\scripts\build-installer.ps1 -Arch x64
```

## Get the models

The models are not in git. This script downloads about 190 MB into the repo-root `models\` folder.
URLs, sizes and SHA-256s come from [shared/models.json](../shared/models.json):

```powershell
.\scripts\fetch-models.ps1
```

It fetches:

| File | Source |
|---|---|
| `kokoro-v1.0.int8.onnx`, `voices-v1.0.bin` | [kokoro-onnx release model-files-v1.0](https://github.com/thewh1teagle/kokoro-onnx/releases/tag/model-files-v1.0) |
| `en_US-lessac-medium.onnx` + `.json` | [rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices) |
| `espeak-ng\espeak-ng.dll` + `espeak-ng-data` | the win_arm64 wheel of [espeakng-loader](https://pypi.org/project/espeakng-loader/) (SHA-256 checked) |

Use `-CopyFrom ..\bench\models` to reuse files you already downloaded, and `-Arch x64` for the
x64 espeak-ng library.

The app looks for a `models` folder in these places, in order:

1. The folder named by the `READALOUD_MODELS` environment variable.
2. A `models` folder next to `ReadAloud.exe`.
3. A `models` folder in any parent folder. This is why a dev build inside the repo finds the repo's
   `models\` folder.

For a published copy, either run `.\scripts\fetch-models.ps1 -Dest publish\models` or copy `models\`
next to the exe.

## Run

```powershell
.\publish\ReadAloud.exe        # or src\ReadAloud\bin\Release\net8.0-windows\win-arm64\ReadAloud.exe
```

A tray icon appears. To use it, select text anywhere and press **Ctrl+Alt+R**. Press it again to stop.

The tray menu has **Stop**, **Voice** (Kokoro or Piper), **Settings…** and **Exit**. Double-clicking
the tray icon also opens Settings.

### Settings window

Changes apply as soon as you click Save, with no restart.

- **Hotkey:** click the box and press the new combination. The window checks it as you go and shows
  the result under the box:
  - ⛔ **Can't save:** the combination has no modifier, or only Shift. Also blocked: a combination
    another app already holds. To find out, the window tries `RegisterHotKey` live.
  - ⚠ **Can save, with a warning:** a well-known Windows shortcut (Win+E, Alt+Tab, Ctrl+Shift+Esc and
    others), a common app shortcut (Ctrl+C/V/X/Z/A/S/B/I/U, browser and Office Ctrl+Shift combinations
    and others), or an overlap with a PowerToys Keyboard Manager remap. The remaps come from the
    active profile in `%LOCALAPPDATA%\Microsoft\PowerToys\Keyboard Manager`.
  - On Save, the new hotkey is registered *before* the old one is released. If registration fails,
    the old hotkey keeps working.
- **Voice:** Kokoro (with a list of all the Kokoro voices) or Piper.
- **Speed:** 0.5× to 2.0×.
- **Start ReadAloud when I sign in to Windows:** adds or removes a `ReadAloud` value under
  `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`. No admin needed.

Settings are saved to `%APPDATA%\ReadAloud\settings.json`, for example
`{ "Hotkey": "Ctrl+Alt+R", "Voice": "kokoro", "KokoroVoice": "af_heart", "Speed": 1.0 }`.
`ReadAloud.exe --settings` starts the app with the Settings window open.
- **Log:** `%APPDATA%\ReadAloud\readaloud.log` records the capture method, the time to first audio
  and any errors.
- **Dev build:** a framework-dependent build needs the .NET 8 Desktop runtime. With a per-user SDK,
  set `$env:DOTNET_ROOT = "$env:LOCALAPPDATA\Microsoft\dotnet"` before running the exe.

### How it works

1. **Hotkey:** `RegisterHotKey` on a message-only window.
2. **Selection:** the order depends on the app in front.
   - **Chromium, Electron, Firefox and Office** (Chrome, Edge and its PDF viewer, the Claude desktop
     app, VS Code, Word, Outlook): the clipboard first. These apps only expose text through UI
     Automation when they detect a screen reader, so UI Automation is tried last.
   - **Terminals** (Windows Terminal, the classic console): UI Automation first, then Ctrl+Insert.
     They never get Ctrl+C, because that would interrupt the running command.
   - **Everything else** (Notepad, File Explorer, …): UI Automation `TextPattern.GetSelection()`
     first, then Ctrl+C, `WM_COPY` and Ctrl+Insert.

   The clipboard path works like this:
   - It waits until the hotkey's keys are physically released (up to 2 s), so the simulated
     Ctrl+C isn't seen as Ctrl+Alt+C.
   - It sends Ctrl+C as paced scan-code key events, so key remappers and dictation tools don't
     reorder them.
   - It watches `GetClipboardSequenceNumber` for up to 800 ms to see when the copy lands.
   - It restores your previous clipboard contents, including non-text formats. The restored copy is
     marked so it isn't added to the Win+V clipboard history again.
   - All of this runs on a short-lived thread. If ReadAloud's main thread stayed the clipboard owner,
     the next app's copy would hang on it, which is the "works once, then fails" bug.

   An unassigned key (VK E8) is sent first, so releasing Alt doesn't focus the app's menu bar.
   Terminals don't get it, because any key press clears a terminal's selection.

   If the window in front runs as administrator, Windows blocks ReadAloud from sending it keys or
   reading it (UIPI). ReadAloud then tells you that, instead of "nothing selected".

   Each capture is logged with every method tried, its result and how long it took. To also log
   the captured text, set `READALOUD_LOG_TEXT=1`; it's off by default for privacy.
   Per-app test results are in [capture-results.md](capture-results.md).
3. **Speech:** the text is split into sentences. If the first sentence is long (more than 60
   characters), it's also cut at its first comma, semicolon, colon or dash, so the first audio is ready
   sooner. On a 105-character first sentence with Kokoro, that cut the time to first audio from about
   1.4 s to about 0.84 s. Sentence N+1 is synthesized while sentence N plays, with 2 sentences buffered
   ahead. Playback goes through NAudio `WaveOutEvent`.

## Tests

| Command | What it checks |
|---|---|
| `dotnet test tests\ReadAloud.Tests -c Release` | Unit tests (55): parsing hotkeys, the conflict rules, reading PowerToys config, the live hotkey swap (including a failed swap keeping the old hotkey), the Settings window's inline messages, splitting text for streaming, settings save/load, and the HKCU Run entry |
| `ReadAloud.exe --parity` | The C# espeak/Kokoro tokenizer gives the same tokens as Python `kokoro-onnx` (reference: `shared\kokoro\kokoro_reference.json`, made by `shared\kokoro\make_reference.py`) |
| `ReadAloud.exe --selftest [--voice kokoro\|piper] [--out x.wav]` | Synthesizes a fixed 3-sentence text to a WAV and reports load time, time to first audio, total time and real-time factor. Fails if the first audio takes 2 s or more or the audio is empty |
| `ReadAloud.exe --play-test [--voice ...]` | Plays the same text through the speakers using the streaming player |
| `ReadAloud.exe --capture-test` | Opens Notepad, pastes text, selects all, and checks UIA capture, clipboard capture and clipboard restore |
| `.\scripts\e2e-settings-test.ps1` | Settings window in the real app, driven through UI Automation: records hotkeys and checks the inline messages (no modifier, Ctrl+C, a combination held by another app, a free combination), changes speed and voice, saves, then checks that the old hotkey was released and the new hotkey reads Notepad text right away |
| `.\scripts\build-installer.ps1` then `.\scripts\test-installer.ps1` | Builds `windows\dist\ReadAloud-*.zip` and runs two rounds. Round 1 installs to the real location with start-with-Windows on, checks the files, shortcut, Settings → Apps entry and Run entry, launches ReadAloud from the Start menu shortcut (checking the first-run tip), runs the Notepad hotkey test against the installed app, uninstalls the way Settings → Apps does, and checks that everything is gone. Round 2 installs to a custom folder, removes it with `Uninstall.cmd`, and checks again. It also checks the error you get when the models are missing |
| `.\scripts\app-capture-test.ps1 [-Apps …] [-Fresh]` | Real apps, on screen: Notepad, Edge, Chrome (including a 1.5 s hotkey hold), a PDF in Edge, VS Code, Word, File Explorer (rename box), Windows Terminal and the classic console. For each it selects known text, presses the real Ctrl+Alt+R and checks that the captured text matches and speech starts. It writes `windows\capture-results.md` as it goes and skips apps that already passed when re-run. Browsers and VS Code use throwaway profiles. Keys only go to windows the test opened, only processes it started are closed, and the clipboard is restored |
| `.\scripts\e2e-hotkey-test.ps1 [-Exe path]` | Full app: starts the tray app, selects text in Notepad, presses Ctrl+Alt+R, checks that capture and speech started, presses it again and checks that speech stopped |

The tests that use Notepad drive the real desktop, so don't touch the keyboard while they run.

## Licensing notes

- espeak-ng is GPL-3.0. It's loaded at runtime from `models\espeak-ng`, not linked into the app.
- Kokoro-82M is Apache-2.0, kokoro-onnx is MIT, and Piper voices are MIT (check each voice's model card).
