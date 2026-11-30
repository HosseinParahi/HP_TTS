# windows_TTS: ReadAloud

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
  CPU. In the benchmark the NPU gave no benefit; see [bench/RESULTS.md](bench/RESULTS.md).
- **Phonemes:** espeak-ng, called directly from C# via P/Invoke. This is a C# port of the
  `phonemizer` + `kokoro-onnx` tokenizer, and its tokens match the Python output exactly on the
  parity set. There's no Python at runtime.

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
dotnet build WindowsTTS.sln -c Release
```

Or make a self-contained folder that needs no installed .NET runtime:

```powershell
dotnet publish src\ReadAloud\ReadAloud.csproj -c Release -r win-arm64 --self-contained true -o publish
```

## Get the models

The models are not in git. This script downloads about 190 MB into `models\`:

```powershell
.\scripts\fetch-models.ps1
```

It fetches:

| File | Source |
|---|---|
| `kokoro-v1.0.int8.onnx`, `voices-v1.0.bin` | [kokoro-onnx release model-files-v1.0](https://github.com/thewh1teagle/kokoro-onnx/releases/tag/model-files-v1.0) |
| `en_US-lessac-medium.onnx` + `.json` | [rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices) |
| `espeak-ng\espeak-ng.dll` + `espeak-ng-data` | the win_arm64 wheel of [espeakng-loader](https://pypi.org/project/espeakng-loader/) (SHA-256 checked) |

Use `-CopyFrom bench\models` to reuse files you already downloaded.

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
2. **Selection:** it first tries UI Automation `TextPattern.GetSelection()` on the focused element.
   That runs on an MTA thread with a 1.5 s timeout. If it finds nothing, it falls back to the
   clipboard: save the clipboard, wait for the hotkey's modifiers to be released, send Ctrl+C, read
   the text, then restore the clipboard.
3. **Speech:** the text is split into sentences. If the first sentence is long (more than 60
   characters), it's also cut at its first comma, semicolon, colon or dash, so the first audio is ready
   sooner. On a 105-character first sentence with Kokoro, that cut the time to first audio from about
   1.4 s to about 0.84 s. Sentence N+1 is synthesized while sentence N plays, with 2 sentences buffered
   ahead. Playback goes through NAudio `WaveOutEvent`.

## Tests

| Command | What it checks |
|---|---|
| `dotnet test tests\ReadAloud.Tests -c Release` | Unit tests (55): parsing hotkeys, the conflict rules, reading PowerToys config, the live hotkey swap (including a failed swap keeping the old hotkey), the Settings window's inline messages, splitting text for streaming, settings save/load, and the HKCU Run entry |
| `ReadAloud.exe --parity tests\parity\kokoro_reference.json` | The C# espeak/Kokoro tokenizer gives the same tokens as Python `kokoro-onnx` (reference made by `tests\parity\make_reference.py`) |
| `ReadAloud.exe --selftest [--voice kokoro\|piper] [--out x.wav]` | Synthesizes a fixed 3-sentence text to a WAV and reports load time, time to first audio, total time and real-time factor. Fails if the first audio takes 2 s or more or the audio is empty |
| `ReadAloud.exe --play-test [--voice ...]` | Plays the same text through the speakers using the streaming player |
| `ReadAloud.exe --capture-test` | Opens Notepad, pastes text, selects all, and checks UIA capture, clipboard capture and clipboard restore |
| `.\scripts\e2e-settings-test.ps1` | Settings window in the real app, driven through UI Automation: records hotkeys and checks the inline messages (no modifier, Ctrl+C, a combination held by another app, a free combination), changes speed and voice, saves, then checks that the old hotkey was released and the new hotkey reads Notepad text right away |
| `.\scripts\e2e-hotkey-test.ps1` | Full app: starts the tray app, selects text in Notepad, presses Ctrl+Alt+R, checks that capture and speech started, presses it again and checks that speech stopped |

The tests that use Notepad drive the real desktop, so don't touch the keyboard while they run.

## Licensing notes

- espeak-ng is GPL-3.0. It's loaded at runtime from `models\espeak-ng`, not linked into the app.
- Kokoro-82M is Apache-2.0, kokoro-onnx is MIT, and Piper voices are MIT (check each voice's model card).
