# Platform status

| Platform | Status | Folder | Notes |
|---|---|---|---|
| Windows 11 on ARM64 (Snapdragon X) | ✅ Released: [v1.1.0-win-arm64](https://github.com/HosseinParahi/HP_TTS/releases/tag/v1.1.0-win-arm64) | [windows/](../windows/) | C# .NET 8 WinForms tray app with ONNX Runtime on the CPU. Built and tested on an ASUS Zenbook A14 (Snapdragon X X1-26-100). |
| Windows 10/11 x64 (Intel/AMD) | 🚧 In progress | [windows/](../windows/) | Same codebase. Build with `-Arch x64` / `-r win-x64`. Needs testing on an x64 PC and its own release (tag `v1.1.0-win-x64`). |
| macOS on Apple silicon (M-series) | ✅ Built and tested (not notarized) | [macos/](../macos/) | Native Swift menu-bar app with ONNX Runtime on the CPU (Core ML benchmarked, no gain). Built and tested on HP's Mac mini (M4) over SSH; capture tested in TextEdit, Safari, Chrome, Brave and Terminal. See [macos/README.md](../macos/README.md). |

## Shared across platforms

- **Voices and models:** [shared/models.json](../shared/models.json) (URLs, sizes, SHA-256s, plus the
  espeak-ng wheel for each OS and arch).
- **Tokenizer parity data:** [shared/kokoro/](../shared/kokoro/). Every port must reproduce
  `kokoro_reference.json` exactly.
- **Test texts:** [shared/texts.json](../shared/texts.json).
- **Behaviour and lessons learned:** [architecture.md](architecture.md).

## Release tags

Each platform/arch gets its own tag, for example `v1.1.0-win-arm64`, `v1.1.0-win-x64`,
`v1.0.0-macos-arm64`. See [releasing.md](releasing.md).
