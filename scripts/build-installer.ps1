<#
.SYNOPSIS
  Builds the ReadAloud installer: dist\ReadAloud-<version>-win-arm64.zip

.DESCRIPTION
  1. dotnet publish (self-contained, win-arm64)
  2. makes sure the models are present (scripts\fetch-models.ps1; reuses bench\models if there)
  3. stages app\ + models\ + Install/Uninstall scripts and zips them

  Models are bundled so installing needs no network (GitHub downloads can be very slow).
  To install: extract the zip and double-click Install.cmd (per-user, no admin).
#>
param([string]$Configuration = "Release")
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
$name = "ReadAloud-$version-win-arm64"
$stage = Join-Path $dist $name
$zip = Join-Path $dist "$name.zip"

if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
if (Test-Path $zip) { Remove-Item $zip -Force }
New-Item -ItemType Directory -Force $stage | Out-Null

Write-Host "== publish ($Configuration, self-contained win-arm64)"
& $dotnet publish (Join-Path $root "src\ReadAloud\ReadAloud.csproj") -c $Configuration -r win-arm64 `
    --self-contained true -p:DebugType=none -o (Join-Path $stage "app") | Out-Host
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed" }

Write-Host "== models"
$models = Join-Path $root "models"
$copyFrom = Join-Path $root "bench\models"
if (Test-Path $copyFrom) { & (Join-Path $PSScriptRoot "fetch-models.ps1") -Dest $models -CopyFrom $copyFrom }
else { & (Join-Path $PSScriptRoot "fetch-models.ps1") -Dest $models }
New-Item -ItemType Directory (Join-Path $stage "models") | Out-Null
foreach ($f in "kokoro-v1.0.int8.onnx", "voices-v1.0.bin", "en_US-lessac-medium.onnx", "en_US-lessac-medium.onnx.json") {
    Copy-Item (Join-Path $models $f) (Join-Path $stage "models")
}
Copy-Item (Join-Path $models "espeak-ng") (Join-Path $stage "models") -Recurse

Write-Host "== installer scripts"
Copy-Item (Join-Path $root "installer\*") $stage
@"
ReadAloud $version (Windows on ARM64)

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
