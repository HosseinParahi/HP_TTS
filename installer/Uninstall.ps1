<#
.SYNOPSIS
  Removes ReadAloud for the current user: app files, Start menu shortcut, start-with-Windows
  entry, Settings > Apps entry, and (unless -KeepSettings) its settings and log.
#>
param(
    [string]$InstallDir = $PSScriptRoot,
    [switch]$KeepSettings,
    [switch]$Quiet
)
$ErrorActionPreference = "Stop"
function Say($msg) { if (-not $Quiet) { Write-Host $msg } }

$InstallDir = [IO.Path]::GetFullPath($InstallDir)
$exe = Join-Path $InstallDir "ReadAloud.exe"
# Safety: only ever delete a folder that really is a ReadAloud install.
if (-not (Test-Path $exe) -or -not (Test-Path (Join-Path $InstallDir "Uninstall.ps1"))) {
    throw "$InstallDir doesn't look like a ReadAloud install folder; nothing removed."
}
Set-Location $env:TEMP   # don't hold the folder we're deleting

Get-Process ReadAloud -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($InstallDir, [StringComparison]::OrdinalIgnoreCase) } |
    ForEach-Object { $_ | Stop-Process -Force; $_.WaitForExit(5000) | Out-Null }
Say "Stopped ReadAloud"

# Start-with-Windows entry: written by the installer or by the app's Settings checkbox.
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$run = (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud
if ($run -and $run.IndexOf($InstallDir, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
    Remove-ItemProperty -Path $runKey -Name "ReadAloud"
    Say "Removed start-with-Windows entry"
}

$lnk = Join-Path ([Environment]::GetFolderPath("Programs")) "ReadAloud.lnk"
if (Test-Path $lnk) { Remove-Item $lnk -Force; Say "Removed Start menu shortcut" }

$uk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ReadAloud"
if (Test-Path $uk) { Remove-Item $uk -Recurse -Force; Say "Removed Settings > Apps entry" }

for ($i = 0; $i -lt 5 -and (Test-Path $InstallDir); $i++) {
    try { Remove-Item $InstallDir -Recurse -Force } catch { Start-Sleep -Milliseconds 500 }
}
if (Test-Path $InstallDir) { throw "Could not delete $InstallDir (a file may be in use)." }
Say "Removed $InstallDir"

if (-not $KeepSettings) {
    $data = Join-Path $env:APPDATA "ReadAloud"
    if (Test-Path $data) { Remove-Item $data -Recurse -Force; Say "Removed settings and log ($data)" }
}
Say "ReadAloud has been uninstalled."
