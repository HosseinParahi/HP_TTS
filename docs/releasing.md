# Releasing

Each platform and arch is released separately, with its own git tag and GitHub release.

- **Tag:** `v<version>-<platform>-<arch>`, for example `v1.1.0-win-arm64`, `v1.1.0-win-x64` or
  `v1.0.0-macos-arm64`.
- **Release title:** `ReadAloud <version> — <platform label>`, for example
  "ReadAloud 1.1.0 — Windows on ARM (Snapdragon)".
- **Version:** the same number for all platforms when they ship the same features. The arch is in
  the tag, not in the version.

## Windows

You need these, all per-user (no admin):

- **.NET 8 SDK** in `%LOCALAPPDATA%\Microsoft\dotnet`.
- **Inno Setup 6:** `winget install JRSoftware.InnoSetup --scope user`. That puts `ISCC.exe` in
  `%LOCALAPPDATA%\Programs\Inno Setup 6`.
- **gh** (GitHub CLI), logged in as the repo owner.

### 1. Version and tests

1. Bump `<Version>` in `windows/src/ReadAloud/ReadAloud.csproj`. The installer, the setup.exe name and
   Settings → Apps all read it from there.
2. Run the full test suite on the target machine (see [CLAUDE.md](../CLAUDE.md)). This covers the unit
   tests, `--parity`, `--selftest`, `--capture-test`, the end-to-end scripts, and
   `app-capture-test.ps1 -Fresh`. Commit the updated `windows/capture-results.md`.

### 2. Build

```powershell
cd windows
.\scripts\build-installer.ps1 -Arch arm64      # or -Arch x64
```

This creates, in `windows\dist\`:

| File | What it is |
|---|---|
| `ReadAloud-Setup-<ver>-win-<arch>.exe` | The Inno Setup installer, built from [windows/installer/ReadAloud.iss](../windows/installer/ReadAloud.iss). Per-user (`PrivilegesRequired=lowest`), installs to `%LOCALAPPDATA%\Programs\ReadAloud`. |
| `ReadAloud-<ver>-win-<arch>.zip` | Zip installer: `app\`, `models\`, `Install.cmd`/`.ps1`, `Uninstall.cmd`/`.ps1`, and `arch.txt`. |

What the build script does:

1. Publishes self-contained for `win-<arch>`. The .NET runtime is bundled, so users don't need to
   install it. The build goes into `windows\dist\build-win-<arch>`, so it doesn't break dev builds.
2. Fetches or checks the models against [shared/models.json](../shared/models.json), including the
   per-arch espeak-ng.
3. Stages the files and zips them.
4. Runs `ISCC /DArch=<arch> /DAppVersion=<ver> /DSourceDir=<stage> /DOutputDir=dist /DIconFile=… ReadAloud.iss`.
   `Arch` sets `ArchitecturesAllowed`: `arm64`, or `x64compatible` for x64, which also allows ARM64
   PCs that run x64 apps under emulation.

If `ISCC.exe` isn't found, the script skips the setup.exe with a warning. Pass `-Iscc <path>` to point
at it.

### 3. Test the installers on the target machine

Uninstall any installed ReadAloud first.

```powershell
.\scripts\test-setup.ps1        # setup.exe
.\scripts\test-installer.ps1    # zip
```

`test-setup.ps1` checks:

- **Silent install** (`/VERYSILENT /CURRENTUSER /TASKS=startup`): the files, the bundled .NET, the
  shortcut, the Settings → Apps entry and the Run entry.
- **Hotkey read test** with the installed app, in Notepad and Chrome.
- **Silent uninstall** (`/REMOVESETTINGS=1`): everything is removed.
- **Wizard install and uninstall:** clicked through with `BM_CLICK` on the setup's own buttons, with no
  simulated keys.

Both scripts back up and restore the user's settings. Afterwards, reinstall the release build for the
user with their usual options, for example
`ReadAloud-Setup-<ver>-win-<arch>.exe /VERYSILENT /CURRENTUSER /TASKS=startup` if start at sign-in was
on.

### 4. Publish

```powershell
gh release create v<ver>-win-<arch> -R HosseinParahi/HP_TTS --target main `
  --title "ReadAloud <ver> — Windows on ARM (Snapdragon)" --notes-file notes.md `
  windows\dist\ReadAloud-Setup-<ver>-win-<arch>.exe windows\dist\ReadAloud-<ver>-win-<arch>.zip
```

The release notes should cover:

- the features
- the requirements (Windows version, CPU arch, about 410 MB of disk space, no admin, no .NET install)
- the install steps
- a SmartScreen note: the installer is unsigned, so users click **More info → Run anyway**
- the uninstall steps
- the changelog

Use [v1.1.0-win-arm64](https://github.com/HosseinParahi/HP_TTS/releases/tag/v1.1.0-win-arm64) as the
template.

To add or replace a file on an existing release:
`gh release upload <tag> <file> --clobber -R HosseinParahi/HP_TTS`.

### Signing (not done yet)

The setup.exe and ReadAloud.exe aren't code-signed, which is why SmartScreen warns. To sign them, get a
code-signing certificate, then run `signtool sign` on `ReadAloud.exe` before staging and on the setup.exe
after ISCC. Inno Setup's `SignTool=` directive can do the second step.

## Released

| Tag | Date | Files |
|---|---|---|
| [v1.1.0-win-arm64](https://github.com/HosseinParahi/HP_TTS/releases/tag/v1.1.0-win-arm64) | 2026-12-01 | `ReadAloud-Setup-1.1.0-win-arm64.exe` (189 MB), `ReadAloud-1.1.0-win-arm64.zip` (225 MB) |
