<#
.SYNOPSIS
  Download the ReadAloud voice models and espeak-ng into a models folder.

.DESCRIPTION
  Reads shared\models.json (the source of truth for URLs, sizes and SHA-256s):
  - Kokoro-82M int8 + voices, Piper en_US-lessac-medium
  - espeak-ng library + espeak-ng-data for the chosen Windows arch, from the espeakng-loader wheel

  Files that already exist with the right size and hash are skipped. -CopyFrom copies matching
  files from another folder first (e.g. bench\models) to avoid re-downloading.

.EXAMPLE
  .\windows\scripts\fetch-models.ps1                       # -> <repo>\models, arm64 espeak
  .\windows\scripts\fetch-models.ps1 -Arch x64 -Dest D:\rt\models
  .\windows\scripts\fetch-models.ps1 -CopyFrom .\bench\models
#>
param(
    [string]$Dest = (Join-Path $PSScriptRoot "..\..\models"),
    [string]$CopyFrom = "",
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64"
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$manifest = Get-Content (Join-Path $PSScriptRoot "..\..\shared\models.json") -Raw | ConvertFrom-Json
New-Item -ItemType Directory -Force $Dest | Out-Null
$Dest = (Resolve-Path $Dest).Path

function Test-File($path, $f) {
    (Test-Path $path) -and (Get-Item $path).Length -eq $f.size -and
        (Get-FileHash $path -Algorithm SHA256).Hash.ToLower() -eq $f.sha256
}

foreach ($f in $manifest.files) {
    $target = Join-Path $Dest $f.name
    if (Test-File $target $f) { Write-Host "ok        $($f.name)"; continue }
    if ($CopyFrom -and (Test-File (Join-Path $CopyFrom $f.name) $f)) {
        Copy-Item (Join-Path $CopyFrom $f.name) $target -Force
        Write-Host "copied    $($f.name)"; continue
    }
    Write-Host "download  $($f.name) ..."
    curl.exe -fL --retry 3 -C - -o $target $f.url
    if ($LASTEXITCODE -ne 0) { throw "download failed: $($f.url)" }
    if (-not (Test-File $target $f)) { throw "size/hash mismatch for $($f.name)" }
}

# espeak-ng: native build shipped in the espeakng-loader wheel (GPL-3.0, loaded at runtime).
$espeak = $manifest.espeak_ng
$wheelInfo = $espeak.wheels."win-$Arch"
$espeakDir = Join-Path $Dest "espeak-ng"
$stamp = Join-Path $espeakDir "wheel.txt"
if ((Test-Path (Join-Path $espeakDir $wheelInfo.library)) -and (Test-Path $stamp) -and ((Get-Content $stamp) -eq $wheelInfo.file)) {
    Write-Host "ok        espeak-ng ($Arch)"
} else {
    $meta = Invoke-RestMethod "https://pypi.org/pypi/$($espeak.package)/$($espeak.version)/json"
    $url = ($meta.urls | Where-Object { $_.filename -eq $wheelInfo.file } | Select-Object -First 1).url
    if (-not $url) { throw "wheel $($wheelInfo.file) not found on PyPI" }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("espeak_" + [guid]::NewGuid())
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        $zip = Join-Path $tmp "w.zip"
        Write-Host "download  $($wheelInfo.file) ..."
        curl.exe -fsSL -o $zip $url
        if ((Get-FileHash $zip -Algorithm SHA256).Hash.ToLower() -ne $wheelInfo.sha256) { throw "espeak wheel hash mismatch" }
        Expand-Archive $zip (Join-Path $tmp "x")
        if (Test-Path $espeakDir) { Remove-Item $espeakDir -Recurse -Force }
        New-Item -ItemType Directory -Force $espeakDir | Out-Null
        Copy-Item (Join-Path $tmp "x\espeakng_loader\$($wheelInfo.library)") $espeakDir
        Copy-Item (Join-Path $tmp "x\espeakng_loader\espeak-ng-data") $espeakDir -Recurse
        Set-Content $stamp $wheelInfo.file
        Write-Host "installed espeak-ng ($Arch) -> $espeakDir"
    }
    finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "Models ready in $Dest"
