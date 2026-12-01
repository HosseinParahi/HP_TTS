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
| Windows x64 (Intel/AMD) | 🚧 In progress |
| macOS on Apple silicon | ✅ Built and tested |

Details are in [docs/platforms.md](docs/platforms.md).

## Install (Windows on ARM64)

1. Download the latest Windows ARM64 release from the
   [Releases](../../releases) page.
2. Run it. It installs just for you and needs no admin rights.
3. Select text anywhere and press **Ctrl+Alt+R**.

Full instructions, building from source and tests are in [windows/README.md](windows/README.md).

## Repository layout

| Folder | Contents |
|---|---|
| [windows/](windows/) | The Windows app: C# .NET 8, one codebase for arm64 and x64, plus its installer and tests |
| [macos/](macos/) | The macOS app (Swift menu-bar app) |
| [shared/](shared/) | Data every platform uses: model URLs and checksums, test texts, Kokoro tokenizer reference data |
| [bench/](bench/) | NPU vs CPU benchmark (the NPU didn't help; see [RESULTS.md](bench/RESULTS.md)) |
| [docs/](docs/) | [Architecture and lessons learned](docs/architecture.md), [platform status](docs/platforms.md), [releasing](docs/releasing.md) |

Instructions for coding agents are in [CLAUDE.md](CLAUDE.md).

## Licences

- The voice models are Kokoro-82M (Apache-2.0) and Piper voices (MIT).
- espeak-ng (GPL-3.0) is loaded at runtime, not linked.
- The models aren't stored in this repository; [shared/models.json](shared/models.json) says where they
  come from.
