# HP_TTS: ReadAloud

Select text in **any** app, press **Ctrl+Alt+R**, and hear it read aloud. Press the hotkey again to stop.
The voices run entirely on your own computer, so nothing is sent to the cloud.

- **Voices:** [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (natural, default) and
  [Piper](https://github.com/rhasspy/piper) lessac (fast). Both run on the CPU with ONNX Runtime.
- **Works in:** browsers (including PDFs), Electron apps (VS Code, Claude desktop), File Explorer,
  terminals, Notepad and more. See [windows/capture-results.md](windows/capture-results.md).
- **Tray app:** voice choice, speed, a hotkey recorder that checks for conflicts, and an optional start
  at sign-in.

## Platforms

| Platform | Status |
|---|---|
| Windows 11 on ARM64 (Snapdragon X) | ✅ Available |
| Windows x64 (Intel/AMD) | ✅ Released (tested under emulation) |
| macOS on Apple silicon | 📝 Planned |

Details are in [docs/platforms.md](docs/platforms.md).

## Install (Windows)

1. From the [Releases](../../releases) page, download the setup.exe for your PC:
   - **Snapdragon / ARM64:** `ReadAloud-Setup-1.1.0-win-arm64.exe` (release `v1.1.0-win-arm64`)
   - **Intel or AMD (x64):** `ReadAloud-Setup-1.1.0-win-x64.exe` (release `v1.1.0-win-x64`)
2. Run it. It installs just for you and needs no admin rights.
3. Select text anywhere and press **Ctrl+Alt+R**.

Full instructions, building from source and tests are in [windows/README.md](windows/README.md).

## Repository layout

| Folder | Contents |
|---|---|
| [windows/](windows/) | The Windows app: C# .NET 8, one codebase for arm64 and x64, plus its installer and tests |
| [macos/](macos/) | The macOS app (planned) |
| [shared/](shared/) | Data every platform uses: model URLs and checksums, test texts, Kokoro tokenizer reference data |
| [bench/](bench/) | NPU vs CPU benchmark (the NPU didn't help; see [RESULTS.md](bench/RESULTS.md)) |
| [docs/](docs/) | [Architecture and lessons learned](docs/architecture.md), [platform status](docs/platforms.md), [releasing](docs/releasing.md) |

Instructions for coding agents are in [CLAUDE.md](CLAUDE.md).

## Licences

- The voice models are Kokoro-82M (Apache-2.0) and Piper voices (MIT).
- espeak-ng (GPL-3.0) is loaded at runtime, not linked.
- The models aren't stored in this repository; [shared/models.json](shared/models.json) says where they
  come from.
