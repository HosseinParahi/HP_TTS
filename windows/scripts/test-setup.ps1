<#
.SYNOPSIS
  Tests the Inno Setup installer (dist\ReadAloud-Setup-*.exe) on this PC, per-user, no admin:
  1. silent install (/VERYSILENT /CURRENTUSER /TASKS=startup): files, shortcut, Apps entry, Run entry
  2. hotkey read test with the installed app in Notepad and Chrome (app-capture-test.ps1)
  3. silent uninstall (/REMOVESETTINGS=1): everything gone
  4. wizard install (no task) driven through UI Automation (button invokes, no keystrokes), launch
     from the Finish page, then wizard uninstall (answers the confirm + "remove settings?" dialogs)
  The user's settings.json and start-with-Windows entry are backed up and restored. Leaves the
  app NOT installed; reinstall afterwards if needed.
#>
param(
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64",   # which dist\ReadAloud-Setup-*-win-<Arch>.exe to test; or pass -Setup
    [string]$Setup = (Get-ChildItem (Join-Path $PSScriptRoot "..\dist\ReadAloud-Setup-*-win-$Arch.exe") | Select-Object -First 1).FullName
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$A = [System.Windows.Automation.AutomationElement]; $T = [System.Windows.Automation.TreeScope]

$appDir = Join-Path $env:LOCALAPPDATA "Programs\ReadAloud"
$exe = Join-Path $appDir "ReadAloud.exe"
$uninst = Join-Path $appDir "unins000.exe"
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$appsKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6F0B8E57-5C2A-4D41-9B0E-3A2F7C1D8E21}_is1"
$lnk = Join-Path ([Environment]::GetFolderPath("Programs")) "ReadAloud.lnk"
$data = Join-Path $env:APPDATA "ReadAloud"
$results = [ordered]@{}
function Check($n, $ok, $d = "") { $results[$n] = @([bool]$ok, $d); "{0,-38} {1,-4} {2}" -f $n, $(if ($ok) { "ok" } else { "FAIL" }), $d | Write-Host }
function RunValue { (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud }
function Assert-Clean($tag, [bool]$expectData) {
    Check "${tag}: app folder gone" (-not (Test-Path $appDir))
    Check "${tag}: shortcut gone" (-not (Test-Path $lnk))
    Check "${tag}: Run entry gone" (-not (RunValue))
    Check "${tag}: Apps entry gone" (-not (Test-Path $appsKey))
    Check "${tag}: settings $(if ($expectData) {'kept'} else {'removed'})" ((Test-Path $data) -eq $expectData)
    Check "${tag}: no ReadAloud process" (-not (Get-Process ReadAloud -ErrorAction SilentlyContinue))
}
# Find a window of the given process by title, then invoke a button by name (no keystrokes).
# $pids is a scriptblock, re-evaluated each poll (setup.exe starts its wizard as a child process).
# With -hasButton, only a window that has a button of that name counts. The uninstaller's progress
# window is titled "ReadAloud Uninstall" but its message boxes only "Uninstall", so those are
# matched by their button rather than by title.
function Find-Window([scriptblock]$pidSource, [string]$titleLike, [int]$sec = 20, [string]$hasButton = "") {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) {
        $pids = & $pidSource
        foreach ($w in $A::RootElement.FindAll($T::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
            try {
                if ($pids -contains $w.Current.ProcessId -and $w.Current.Name -like $titleLike) {
                    if (-not $hasButton) { return $w }
                    $b = $w.FindFirst($T::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $hasButton)))
                    if ($b) { return $w }
                }
            } catch {}
        }
        Start-Sleep -Milliseconds 300
    }
    throw "window '$titleLike' not found"
}
# Inno's VCL buttons show up as panes without InvokePattern: click them with BM_CLICK posted to the
# button's own window handle (no keystrokes, nothing else can receive it).
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class BM { [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l); }
"@
function Invoke-Button($win, [string]$name, [int]$sec = 15) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) {
        $b = $win.FindAll($T::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $name))) |
            Where-Object { $_.Current.ClassName -in "TNewButton", "Button" -or $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button } |
            Select-Object -First 1
        if ($b -and $b.Current.IsEnabled -and $b.Current.NativeWindowHandle -ne 0) {
            [void][BM]::PostMessage([IntPtr]$b.Current.NativeWindowHandle, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)   # BM_CLICK
            Start-Sleep -Milliseconds 900; return
        }
        Start-Sleep -Milliseconds 300
    }
    throw "button '$name' not found/enabled"
}
function Child-Pids([int]$parent) { @(Get-CimInstance Win32_Process | Where-Object ParentProcessId -eq $parent | ForEach-Object { [int]$_.ProcessId }) }
function Uninstaller-Pids { @(Get-Process | Where-Object { $_.ProcessName -like "_unins*" -or $_.ProcessName -like "_iu*" -or $_.ProcessName -like "unins*" } | ForEach-Object Id) }

if (-not $Setup) { throw "no setup.exe; run build-installer.ps1" }
if (Test-Path $exe) { throw "ReadAloud is installed at $appDir; uninstall it first" }
$runBefore = RunValue
$settingsBackup = if (Test-Path (Join-Path $data "settings.json")) { Get-Content (Join-Path $data "settings.json") -Raw } else { $null }
Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
if ($runBefore) { Remove-ItemProperty $runKey -Name ReadAloud }   # put back at the end

try {
    # ---------- 1. silent install ----------
    $log = Join-Path $env:TEMP "ra_setup_silent.log"
    $p = Start-Process $Setup "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CURRENTUSER /TASKS=startup /LOG=`"$log`"" -PassThru -Wait
    Check "silent install exit 0" ($p.ExitCode -eq 0) "exit $($p.ExitCode)"
    Check "files: exe + models + espeak" ((Test-Path $exe) -and (Test-Path "$appDir\models\kokoro-v1.0.int8.onnx") -and (Test-Path "$appDir\models\espeak-ng\espeak-ng.dll"))
    Check "self-contained (bundled .NET)" ((Test-Path "$appDir\coreclr.dll") -and ((Get-Content "$appDir\ReadAloud.runtimeconfig.json" -Raw) -match "includedFrameworks"))
    # The VC++ runtime must be app-local: a clean PC has no VC++ redistributable. onnxruntime.dll finds it
    # next to the exe; espeak-ng.dll (loaded by absolute path) only next to itself.
    $vcOk = $true
    foreach ($d in $appDir, "$appDir\models\espeak-ng") { foreach ($f in "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll") { if (-not (Test-Path "$d\$f")) { $vcOk = $false } } }
    Check "app-local VC++ runtime" $vcOk
    Check "Start menu shortcut" ((New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath -eq $exe) $lnk
    $u = Get-ItemProperty $appsKey -ErrorAction SilentlyContinue
    Check "Settings>Apps entry" ($u -and $u.DisplayName -eq "ReadAloud") "$($u.DisplayName) $($u.DisplayVersion)"
    Check "Run entry (startup task)" ((RunValue) -eq "`"$exe`"") (RunValue)
    Check "not running after silent install" (-not (Get-Process ReadAloud -ErrorAction SilentlyContinue))

    # ---------- 2. hotkey read in Notepad and Chrome with the installed app ----------
    $tmp = Join-Path $env:TEMP "ra_setup_capture.md"; Remove-Item $tmp -ErrorAction SilentlyContinue
    $cap = & (Join-Path $PSScriptRoot "app-capture-test.ps1") -Exe $exe -Apps Notepad, Chrome -Results $tmp *>&1 | Where-Object { "$_" -match '^\|' } | ForEach-Object { "$_" }
    Remove-Item $tmp -ErrorAction SilentlyContinue
    foreach ($line in $cap) { $cells = $line -split '\|'; Check "read test: $($cells[1].Trim())" ($cells[2].Trim() -eq "ok") (($cells[3..5] | ForEach-Object { $_.Trim() }) -join " / ") }

    # ---------- 3. silent uninstall ----------
    $p = Start-Process $uninst "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /REMOVESETTINGS=1" -PassThru -Wait
    Start-Sleep -Seconds 2   # uninstaller hands off to a temp copy
    for ($i = 0; $i -lt 20 -and (Test-Path $appDir); $i++) { Start-Sleep -Milliseconds 500 }
    Assert-Clean "silent uninstall" $false

    # ---------- 4. wizard install + uninstall (UI Automation, no keys) ----------
    $p = Start-Process $Setup -PassThru
    $setupPid = $p.Id
    $win = Find-Window { @($setupPid) + (Child-Pids $setupPid) } "Setup - ReadAloud*"
    Invoke-Button $win "Next"            # Select Destination Location (default folder)
    Invoke-Button $win "Next"            # Select Additional Tasks (start-at-sign-in left unchecked)
    Invoke-Button $win "Install"         # Ready to Install
    Invoke-Button $win "Finish" 180      # Finish page; "Start ReadAloud now" is ticked
    $p.WaitForExit(30000) | Out-Null
    Check "wizard install" (Test-Path $exe)
    Check "no Run entry without the task" (-not (RunValue))
    $started = $false
    for ($i = 0; $i -lt 20 -and -not $started; $i++) { Start-Sleep -Milliseconds 500; $started = [bool](Get-Process ReadAloud -ErrorAction SilentlyContinue | Where-Object Path -eq $exe) }
    Check "Finish page launched ReadAloud" $started
    Start-Sleep -Seconds 3

    Start-Process $uninst | Out-Null
    $confirm = Find-Window { Uninstaller-Pids } "*Uninstall*" 20 "Yes"
    Invoke-Button $confirm "Yes"         # "Are you sure you want to remove ReadAloud?"
    $ask = Find-Window { Uninstaller-Pids } "*Uninstall*" 60 "Yes"
    Invoke-Button $ask "Yes"             # "Also remove your ReadAloud settings and log?"
    for ($i = 0; $i -lt 40 -and (Uninstaller-Pids).Count -gt 0; $i++) {
        try { $done = Find-Window { Uninstaller-Pids } "*Uninstall*" 1 "OK"; Invoke-Button $done "OK" 2 } catch {}
        Start-Sleep -Milliseconds 500
    }
    for ($i = 0; $i -lt 20 -and (Test-Path $appDir); $i++) { Start-Sleep -Milliseconds 500 }
    Assert-Clean "wizard uninstall" $false
}
finally {
    if ($settingsBackup) { New-Item -ItemType Directory -Force $data | Out-Null; Set-Content (Join-Path $data "settings.json") $settingsBackup -NoNewline }
    if ($runBefore -and -not (Test-Path $exe)) { Write-Host "note: start-with-Windows was on before; reinstall with /TASKS=startup to restore it" }
}
$fail = @($results.Values | Where-Object { -not $_[0] }).Count
if ($fail -eq 0) { "SETUP TEST PASS" } else { "SETUP TEST FAIL ($fail)" }


