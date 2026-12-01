# Releasing

Each platform and arch is released separately, with its own tag: `v<version>-<platform>-<arch>`.

## Windows

1. Bump `<Version>` in `windows/src/ReadAloud/ReadAloud.csproj`.
2. Run the full test suite (see [windows/README.md](../windows/README.md#tests)).
3. Build the installer: `windows\scripts\build-installer.ps1 -Arch arm64` (or `-Arch x64`). The output
   goes to `windows\dist\`.
4. Test install, use and uninstall: `windows\scripts\test-setup.ps1 -Arch <arch>` (setup.exe) and
   `windows\scripts\test-installer.ps1` (zip). The x64 build can be tested on the ARM64 Zenbook, which
   runs it under emulation; afterwards reinstall the ARM64 build, because both share one install.
5. Publish with `gh release create v<version>-win-<arch>` and upload `ReadAloud-Setup-<version>-win-<arch>.exe`
   and `ReadAloud-<version>-win-<arch>.zip` from `windows\dist\`, with their SHA-256s in the notes.
   The files are 200–250 MB, so upload from the build PC; cloud agents can't build the setup.exe.

The details of the `setup.exe` (Inno Setup) build are added together with the installer script.
