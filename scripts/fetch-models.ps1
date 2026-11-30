<#
.SYNOPSIS
  Download the ReadAloud voice models and espeak-ng into a models folder.

.DESCRIPTION
  - Kokoro-82M int8 + voices (kokoro-onnx GitHub release model-files-v1.0)
  - Piper en_US-lessac-medium (Hugging Face rhasspy/piper-voices)
  - espeak-ng.dll (win-arm64) + espeak-ng-data, from the espeakng-loader wheel on PyPI

  Files that already exist with the right size are skipped. -CopyFrom copies
  matching files from another folder first (e.g. bench\models) to avoid re-downloading.

.EXAMPLE
  .\scripts\fetch-models.ps1                       # -> <repo>\models
  .\scripts\fetch-models.ps1 -Dest .\src\ReadAloud\bin\Release\net8.0-windows\win-arm64\models
  .\scripts\fetch-models.ps1 -CopyFrom .\bench\models
#>
param(
    [string]$Dest = (Join-Path $PSScriptRoot "..\models"),
    [string]$CopyFrom = ""
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
New-Item -ItemType Directory -Force $Dest | Out-Null
$Dest = (Resolve-Path $Dest).Path

$kokoro = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"
$piper  = "https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium"
$files = @(
    @{ Name = "kokoro-v1.0.int8.onnx";          Url = "$kokoro/kokoro-v1.0.int8.onnx";          Size = 92361271 },
    @{ Name = "voices-v1.0.bin";                Url = "$kokoro/voices-v1.0.bin";                Size = 28214398 },
    @{ Name = "en_US-lessac-medium.onnx";       Url = "$piper/en_US-lessac-medium.onnx";       Size = 63201294 },
    @{ Name = "en_US-lessac-medium.onnx.json";  Url = "$piper/en_US-lessac-medium.onnx.json";  Size = 0 }
)

foreach ($f in $files) {
    $target = Join-Path $Dest $f.Name
    $okSize = { param($p) (Test-Path $p) -and ($f.Size -eq 0 -or (Get-Item $p).Length -eq $f.Size) }
    if (& $okSize $target) { Write-Host "ok        $($f.Name)"; continue }
    if ($CopyFrom -and (& $okSize (Join-Path $CopyFrom $f.Name))) {
        Copy-Item (Join-Path $CopyFrom $f.Name) $target -Force
        Write-Host "copied    $($f.Name)"; continue
    }
    Write-Host "download  $($f.Name) ..."
    curl.exe -fL --retry 3 -C - -o $target $f.Url
    if ($LASTEXITCODE -ne 0) { throw "download failed: $($f.Url)" }
    if (-not (& $okSize $target)) { throw "size mismatch for $($f.Name)" }
}

# espeak-ng: native win-arm64 build shipped in the espeakng-loader wheel (GPL-3.0, loaded at runtime).
$espeakDir = Join-Path $Dest "espeak-ng"
if (-not (Test-Path (Join-Path $espeakDir "espeak-ng.dll"))) {
    $meta = Invoke-RestMethod "https://pypi.org/pypi/espeakng-loader/0.2.4/json"
    $wheel = $meta.urls | Where-Object { $_.filename -like "*win_arm64.whl" } | Select-Object -First 1
    if (-not $wheel) { throw "no win_arm64 wheel for espeakng-loader" }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("espeak_" + [guid]::NewGuid())
    New-Item -ItemType Directory $tmp | Out-Null
    $zip = Join-Path $tmp "w.zip"
    Write-Host "download  $($wheel.filename) ..."
    curl.exe -fsSL -o $zip $wheel.url
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $wheel.digests.sha256) { throw "espeak wheel hash mismatch" }
    Expand-Archive $zip (Join-Path $tmp "x")
    New-Item -ItemType Directory -Force $espeakDir | Out-Null
    Copy-Item (Join-Path $tmp "x\espeakng_loader\espeak-ng.dll") $espeakDir
    Copy-Item (Join-Path $tmp "x\espeakng_loader\espeak-ng-data") $espeakDir -Recurse
    Remove-Item $tmp -Recurse -Force
    Write-Host "installed espeak-ng -> $espeakDir"
} else { Write-Host "ok        espeak-ng" }

Write-Host "Models ready in $Dest"
