# Releasing

Each platform and arch is released separately, with its own tag: `v<version>-<platform>-<arch>`.

## Windows

1. Bump `<Version>` in `windows/src/ReadAloud/ReadAloud.csproj`.
2. Run the full test suite (see [windows/README.md](../windows/README.md#tests)).
3. Build the installer: `windows\scripts\build-installer.ps1 -Arch arm64` (or `-Arch x64`). The output
   goes to `windows\dist\`.
4. Test install, use and uninstall: `windows\scripts\test-installer.ps1`.
5. Publish with `gh release create` and upload the installer files from `windows\dist\`.

The details of the `setup.exe` (Inno Setup) build are added together with the installer script.
