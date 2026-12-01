# Platform status

| Platform | Status | Folder | Notes |
|---|---|---|---|
| Windows 11 on ARM64 (Snapdragon X) | ✅ Done | [windows/](../windows/) | C# .NET 8 WinForms tray app with ONNX Runtime on the CPU. Built and tested on an ASUS Zenbook A14 (Snapdragon X X1-26-100). |
| Windows 10/11 x64 (Intel/AMD) | ✅ Released (`v1.1.1-win-x64`) | [windows/](../windows/) | Same codebase, built with `-Arch x64` / `-r win-x64`. Tested under x64 emulation on the Zenbook: tokenizer parity, both voices, 72/72 unit tests, setup.exe install/hotkey read/uninstall. 1.1.0 failed on a real Intel/AMD PC without the VC++ runtime (fixed in 1.1.1 by bundling it); 1.1.1 not yet retried there. |
| macOS on Apple silicon (M-series) | 📝 Planned | [macos/](../macos/) | Native app, built on HP's Mac mini (`fzmacmini`) over SSH. See [macos/README.md](../macos/README.md). |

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
