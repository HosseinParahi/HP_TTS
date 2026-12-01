<#
.SYNOPSIS
  Builds the ReadAloud installers into windows\dist\:
    ReadAloud-Setup-<version>-win-<arch>.exe   (Inno Setup, per-user; needs ISCC)
    ReadAloud-<version>-win-<arch>.zip         (zip + Install.cmd, no tools needed)

.DESCRIPTION
  1. dotnet publish (self-contained, win-arm64 by default; -Arch x64 for Intel/AMD PCs)
  2. makes sure the models are present (fetch-models.ps1 reads shared\models.json; reuses bench\models)
  3. stages app\ + models\ + Install/Uninstall scripts and zips them

  Models are bundled so installing needs no network (GitHub downloads can be very slow).
  To install: extract the zip and double-click Install.cmd (per-user, no admin).
#>
param(
    [string]$Configuration = "Release",
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64",  # x64 tested under emulation on ARM64
    [string]$Iscc = ""                                    # path to ISCC.exe; found automatically if empty
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$dist = Join-Path $root "dist"

# dotnet: PATH, then the per-user install location
$dotnet = (Get-Command dotnet -ErrorAction SilentlyContinue).Source
if (-not $dotnet -and (Test-Path "$env:LOCALAPPDATA\Microsoft\dotnet\dotnet.exe")) {
    $dotnet = "$env:LOCALAPPDATA\Microsoft\dotnet\dotnet.exe"
    $env:DOTNET_ROOT = "$env:LOCALAPPDATA\Microsoft\dotnet"
}
if (-not $dotnet) { throw ".NET 8 SDK not found. See README (Build)." }

[xml]$proj = Get-Content (Join-Path $root "src\ReadAloud\ReadAloud.csproj")
$version = ($proj.Project.PropertyGroup | ForEach-Object { $_.Version } | Where-Object { $_ } | Select-Object -First 1)
if (-not $version) { $version = "0.0.0" }
$rid = "win-$Arch"
$name = "ReadAloud-$version-$rid"
$stage = Join-Path $dist $name
$zip = Join-Path $dist "$name.zip"

if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
if (Test-Path $zip) { Remove-Item $zip -Force }
New-Item -ItemType Directory -Force $stage | Out-Null

Write-Host "== publish ($Configuration, self-contained $rid)"
& $dotnet publish (Join-Path $root "src\ReadAloud\ReadAloud.csproj") -c $Configuration -r $rid `
    --self-contained true -p:DebugType=none -o (Join-Path $stage "app") `
    --artifacts-path (Join-Path $dist "build-$rid")   # keep self-contained build files out of src\*\bin (they break dev runs) | Out-Host
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed" }

# Visual C++ runtime, app-local: onnxruntime.dll and espeak-ng.dll need msvcp140/vcruntime140, and a
# clean Windows PC may not have the VC++ redistributable (installing it needs admin). Copies go next to
# ReadAloud.exe (for onnxruntime.dll) and, further down, next to espeak-ng.dll: NativeLibrary.Load of
# an absolute path resolves that DLL's dependencies from its own folder and System32, not the exe's.
Write-Host "== Visual C++ runtime ($rid, app-local)"
$vc = (Get-Content (Join-Path $root "..\shared\models.json") -Raw | ConvertFrom-Json).vc_runtime
$vcWheel = $vc.wheels.$rid
$vcCache = Join-Path $dist "vc_runtime-$rid"
if (-not (Test-Path (Join-Path $vcCache $vcWheel.file))) {
    New-Item -ItemType Directory -Force $vcCache | Out-Null
    $meta = Invoke-RestMethod "https://pypi.org/pypi/$($vc.package)/$($vc.version)/json"
    $url = ($meta.urls | Where-Object { $_.filename -eq $vcWheel.file } | Select-Object -First 1).url
    if (-not $url) { throw "wheel $($vcWheel.file) not found on PyPI" }
    curl.exe -fsSL -o (Join-Path $vcCache $vcWheel.file) $url
    if ($LASTEXITCODE -ne 0) { throw "download failed: $url" }
}
if ((Get-FileHash (Join-Path $vcCache $vcWheel.file) -Algorithm SHA256).Hash.ToLower() -ne $vcWheel.sha256) { throw "VC runtime wheel hash mismatch" }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$wz = [IO.Compression.ZipFile]::OpenRead((Join-Path $vcCache $vcWheel.file))
try {
    foreach ($dll in $vc.dlls) {
        $entry = $wz.Entries | Where-Object { $_.FullName -eq "msvc_runtime-$($vc.version).data/data/Scripts/$dll" } | Select-Object -First 1
        if (-not $entry) { throw "$dll not in $($vcWheel.file)" }
        $target = Join-Path $stage "app\$dll"
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        $sig = Get-AuthenticodeSignature $target
        if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "O=Microsoft Corporation") {
            throw "$dll is not validly signed by Microsoft ($($sig.Status))"
        }
    }
} finally { $wz.Dispose() }
Write-Host ("added {0}" -f ($vc.dlls -join ", "))

Write-Host "== models"
$repo = (Resolve-Path (Join-Path $root "..")).Path
# arm64 uses <repo>\models (what dev builds use); other arches get their own folder because
# the espeak-ng library is per-arch. The voice model files are the same for every arch.
$models = if ($Arch -eq "arm64") { Join-Path $repo "models" } else { Join-Path $repo "models-$rid" }
$copyFrom = Join-Path $repo "bench\models"
if (Test-Path $copyFrom) { & (Join-Path $PSScriptRoot "fetch-models.ps1") -Dest $models -CopyFrom $copyFrom -Arch $Arch }
else { & (Join-Path $PSScriptRoot "fetch-models.ps1") -Dest $models -Arch $Arch }
New-Item -ItemType Directory (Join-Path $stage "models") | Out-Null
foreach ($f in "kokoro-v1.0.int8.onnx", "voices-v1.0.bin", "en_US-lessac-medium.onnx", "en_US-lessac-medium.onnx.json") {
    Copy-Item (Join-Path $models $f) (Join-Path $stage "models")
}
Copy-Item (Join-Path $models "espeak-ng") (Join-Path $stage "models") -Recurse
foreach ($dll in $vc.dlls) { Copy-Item (Join-Path $stage "app\$dll") (Join-Path $stage "models\espeak-ng") }

Write-Host "== installer scripts"
Copy-Item (Join-Path $root "installer\*") $stage -Exclude *.iss
Set-Content (Join-Path $stage "arch.txt") $Arch   # Install.ps1 checks this against the PC
@"
ReadAloud $version (Windows, $rid)

Install:   double-click Install.cmd  (installs for you only, no admin needed)
           -> %LOCALAPPDATA%\Programs\ReadAloud, Start menu shortcut, optional start with Windows
Use:       select text in any app, press Ctrl+Alt+R. Press again to stop.
           Right-click the tray icon for Settings, voices, About and the log.
Uninstall: Settings > Apps > Installed apps > ReadAloud > Uninstall
           (or Uninstall.cmd in the install folder)
"@ | Set-Content (Join-Path $stage "README.txt")

Write-Host "== zip"
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)

$mb = (Get-Item $zip).Length / 1MB
$unpacked = (Get-ChildItem $stage -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Installer: {0}  ({1:N0} MB zipped, {2:N0} MB installed)" -f $zip, $mb, $unpacked)


Write-Host "== setup.exe (Inno Setup)"
if (-not $Iscc) {
    $Iscc = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
        (Join-Path $root "tools\innosetup\ISCC.exe")
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (-not $Iscc) {
    Write-Warning "Inno Setup (ISCC.exe) not found: skipped the setup.exe. Install it with: winget install JRSoftware.InnoSetup --scope user"
} else {
    $setup = Join-Path $dist "ReadAloud-Setup-$version-$rid.exe"
    if (Test-Path $setup) { Remove-Item $setup -Force }
    & $Iscc /Q "/DArch=$Arch" "/DAppVersion=$version" "/DSourceDir=$stage" "/DOutputDir=$dist" `
        "/DIconFile=$(Join-Path $root 'src\ReadAloud\ReadAloud.ico')" (Join-Path $root "installer\ReadAloud.iss") | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)" }
    Write-Host ("Setup:     {0}  ({1:N0} MB)" -f $setup, ((Get-Item $setup).Length / 1MB))
}
