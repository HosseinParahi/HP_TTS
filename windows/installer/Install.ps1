<#
.SYNOPSIS
  Installs ReadAloud for the current user. No admin rights needed.

.DESCRIPTION
  Copies the app and its voice models to %LOCALAPPDATA%\Programs\ReadAloud, adds a Start menu
  shortcut and an entry in Settings > Apps (so it can be uninstalled from there), and optionally
  starts ReadAloud when you sign in. Run it from the extracted ReadAloud zip
  (double-click Install.cmd).

.EXAMPLE
  .\Install.ps1                         # asks about start-with-Windows, then launches ReadAloud
  .\Install.ps1 -StartWithWindows       # opt in without asking
  .\Install.ps1 -Quiet -NoLaunch -InstallDir C:\Temp\ReadAloudTest
#>
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA "Programs\ReadAloud"),
    [switch]$StartWithWindows,
    [switch]$NoLaunch,
    [switch]$Quiet
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$src = $PSScriptRoot
$exeName = "ReadAloud.exe"

function Say($msg) { if (-not $Quiet) { Write-Host $msg } }

if (-not (Test-Path (Join-Path $src "app\$exeName")) -or -not (Test-Path (Join-Path $src "models"))) {
    throw "Run this from the extracted ReadAloud folder (it must contain app\ and models\)."
}
# The hardware, not this PowerShell process: an x64 PowerShell running under emulation on ARM64
# reports X64 from RuntimeInformation.
$cpuArch = (Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture   # 12 = ARM64, 9 = x64
$pkgArch = if (Test-Path (Join-Path $src "arch.txt")) { (Get-Content (Join-Path $src "arch.txt")).Trim() } else { "arm64" }
if ($pkgArch -eq "arm64" -and $cpuArch -ne 12) {
    throw "This build of ReadAloud is for Windows on ARM64 (Snapdragon). Use the x64 build on this PC."
}
if ($pkgArch -eq "x64" -and $cpuArch -ne 9 -and $cpuArch -ne 12) {   # x64 also runs under emulation on ARM64
    throw "This build of ReadAloud is for 64-bit Intel/AMD PCs (x64). This PC's processor architecture code is $cpuArch."
}

$InstallDir = [IO.Path]::GetFullPath($InstallDir)
Say "Installing ReadAloud to $InstallDir"

# Stop a running copy from this location so files can be replaced.
Get-Process ReadAloud -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($InstallDir, [StringComparison]::OrdinalIgnoreCase) } |
    ForEach-Object { $_ | Stop-Process -Force; $_.WaitForExit(5000) | Out-Null }

# Fresh copy of the app (an existing install is replaced; user settings in %APPDATA% are kept).
if (Test-Path (Join-Path $InstallDir $exeName)) { Remove-Item $InstallDir -Recurse -Force }
New-Item -ItemType Directory -Force $InstallDir | Out-Null
Copy-Item (Join-Path $src "app\*") $InstallDir -Recurse -Force
Say "  copied app"
Copy-Item (Join-Path $src "models") $InstallDir -Recurse -Force
Say "  copied voice models"
foreach ($f in "Uninstall.ps1", "Uninstall.cmd") { Copy-Item (Join-Path $src $f) $InstallDir -Force }
Get-ChildItem $InstallDir -Recurse -File | Unblock-File   # drop the downloaded-from-internet mark

$exe = Join-Path $InstallDir $exeName

# Start menu shortcut
$programs = [Environment]::GetFolderPath("Programs")
$lnkPath = Join-Path $programs "ReadAloud.lnk"
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath = $exe
$lnk.WorkingDirectory = $InstallDir
$lnk.IconLocation = "$exe,0"
$lnk.Description = "Read selected text aloud (Ctrl+Alt+R)"
$lnk.Save()
Say "  Start menu shortcut: $lnkPath"

# Settings > Apps entry (per-user)
$version = ((Get-Item $exe).VersionInfo.ProductVersion -split '\+')[0]   # drop the "+<commit>" suffix
$sizeKb = [int]((Get-ChildItem $InstallDir -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
$uk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ReadAloud"
New-Item -Path $uk -Force | Out-Null
$props = @{
    DisplayName = "ReadAloud"; DisplayVersion = "$version"; Publisher = "ReadAloud"
    DisplayIcon = "$exe,0"; InstallLocation = $InstallDir
    UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$InstallDir\Uninstall.ps1`""
    QuietUninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$InstallDir\Uninstall.ps1`" -Quiet"
}
foreach ($k in $props.Keys) { Set-ItemProperty -Path $uk -Name $k -Value $props[$k] }
foreach ($k in "NoModify", "NoRepair") { New-ItemProperty -Path $uk -Name $k -Value 1 -PropertyType DWord -Force | Out-Null }
New-ItemProperty -Path $uk -Name EstimatedSize -Value $sizeKb -PropertyType DWord -Force | Out-Null
Say "  added to Settings > Apps"

# Start with Windows (opt-in)
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$wantStartup = $StartWithWindows.IsPresent
if (-not $wantStartup -and -not $Quiet) {
    $answer = Read-Host "Start ReadAloud automatically when you sign in to Windows? [y/N]"
    $wantStartup = $answer -match '^(y|yes)$'
}
if ($wantStartup) {
    New-Item -Path $runKey -Force | Out-Null
    Set-ItemProperty -Path $runKey -Name "ReadAloud" -Value "`"$exe`""
    Say "  will start when you sign in (change it any time in ReadAloud > Settings)"
}

Say ""
Say "ReadAloud is installed. Select text in any app and press Ctrl+Alt+R to hear it."
Say "Uninstall from Settings > Apps > Installed apps > ReadAloud, or run Uninstall.cmd in $InstallDir."
if (-not $NoLaunch) { Start-Process $exe -WorkingDirectory $InstallDir }
