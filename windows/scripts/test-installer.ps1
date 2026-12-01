<#
.SYNOPSIS
  Full install/uninstall test of dist\ReadAloud-*.zip on this machine (per-user, no admin).

  Round 1 (real location %LOCALAPPDATA%\Programs\ReadAloud, opted in to start with Windows):
    install via Install.cmd -> check files, shortcut, Settings>Apps entry, Run entry ->
    launch from the Start menu shortcut (first-run tip) -> hotkey read test in Notepad ->
    uninstall via the Settings>Apps uninstall command -> check everything is gone.
  Round 2: install to a temp folder, uninstall with Uninstall.cmd, check it's gone.
  Plus: the app shows the "models missing" error when run without models.

  Removes %APPDATA%\ReadAloud (settings + log) as part of uninstall.
#>
param([string]$Zip = (Get-ChildItem (Join-Path $PSScriptRoot "..\dist\ReadAloud-*-win-arm64.zip") | Select-Object -First 1).FullName)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
if (-not $Zip -or -not (Test-Path $Zip)) { throw "No installer zip; run scripts\build-installer.ps1 first." }

$results = [ordered]@{}
function Check($name, $ok, $detail = "") { $results[$name] = @([bool]$ok, $detail) }
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$uk = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ReadAloud"
$lnk = Join-Path ([Environment]::GetFolderPath("Programs")) "ReadAloud.lnk"
$data = Join-Path $env:APPDATA "ReadAloud"
$log = Join-Path $data "readaloud.log"
$real = Join-Path $env:LOCALAPPDATA "Programs\ReadAloud"

function Wait-Log([string]$pattern, [int]$sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern $pattern -Quiet)) { return (Select-String -Path $log -Pattern $pattern | Select-Object -Last 1).Line }
        Start-Sleep -Milliseconds 250
    }
    $null
}
function Assert-Clean($dir, $tag) {
    Check "${tag}: install folder gone" (-not (Test-Path $dir)) $dir
    Check "${tag}: shortcut gone" (-not (Test-Path $lnk)) $lnk
    Check "${tag}: Run entry gone" (-not (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud)
    Check "${tag}: Apps entry gone" (-not (Test-Path $uk))
    Check "${tag}: settings+log gone" (-not (Test-Path $data)) $data
    Check "${tag}: no process" (-not (Get-Process ReadAloud -ErrorAction SilentlyContinue))
}

Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
if (Test-Path $real) { throw "$real already exists; uninstall it first." }
if (Test-Path $data) { Remove-Item $data -Recurse -Force }   # simulate a first run

$work = Join-Path $env:TEMP ("ra_inst_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
try {
    Write-Host "extracting $Zip"
    Expand-Archive $Zip $work
    $pkg = (Get-ChildItem $work -Directory | Select-Object -First 1).FullName

    # ---------- Round 1: real location ----------
    $sw = [Diagnostics.Stopwatch]::StartNew()
    cmd.exe /c "`"$pkg\Install.cmd`" -Quiet -StartWithWindows -NoLaunch"
    Check "R1: Install.cmd exit 0" ($LASTEXITCODE -eq 0) ("{0:N0}s" -f $sw.Elapsed.TotalSeconds)
    $exe = Join-Path $real "ReadAloud.exe"
    Check "R1: exe installed" (Test-Path $exe) $exe
    Check "R1: models installed" ((Test-Path "$real\models\kokoro-v1.0.int8.onnx") -and (Test-Path "$real\models\espeak-ng\espeak-ng.dll"))
    Check "R1: Start menu shortcut" (Test-Path $lnk) $lnk
    $target = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath
    Check "R1: shortcut target" ($target -eq $exe) $target
    $u = Get-ItemProperty $uk -ErrorAction SilentlyContinue
    Check "R1: Settings>Apps entry" ($u -and $u.DisplayName -eq "ReadAloud" -and $u.UninstallString -match "Uninstall.ps1") "$($u.DisplayName) $($u.DisplayVersion), $($u.EstimatedSize) KB"
    $run = (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud
    Check "R1: Run entry (opted in)" ($run -eq "`"$exe`"") $run

    # launch the way a user would: the Start menu shortcut
    Start-Process $lnk
    $ready = Wait-Log "voice ready" 30
    Check "R1: launches from shortcut" ($ready -and $ready -match [regex]::Escape($real)) $ready
    Check "R1: first-run tip" (Wait-Log "first run: showing hotkey tip" 5)
    Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 500

    # hotkey read test in Notepad, with the installed exe
    $e2e = & (Join-Path $PSScriptRoot "e2e-hotkey-test.ps1") -Exe $exe
    Check "R1: hotkey read test" (($e2e | Select-Object -Last 1) -eq "E2E PASS") (($e2e | Where-Object { $_ -match "captured|started" }) -join " / ")

    # uninstall the way Settings > Apps does it (quiet variant)
    $cmd = (Get-ItemProperty $uk).QuietUninstallString
    cmd.exe /c $cmd
    Check "R1: uninstall exit 0" ($LASTEXITCODE -eq 0) $cmd
    Assert-Clean $real "R1"

    # ---------- Round 2: custom folder + Uninstall.cmd ----------
    $test = Join-Path $work "Custom Dir\ReadAloud"
    cmd.exe /c "`"$pkg\Install.cmd`" -Quiet -NoLaunch -InstallDir `"$test`""
    Check "R2: installed to custom dir" (Test-Path "$test\ReadAloud.exe") $test
    Check "R2: no Run entry without opt-in" (-not (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud)
    cmd.exe /c "`"$test\Uninstall.cmd`" -Quiet"
    Assert-Clean $test "R2"

    # ---------- models missing ----------
    $bare = Join-Path $work "bare"
    Copy-Item "$pkg\app" $bare -Recurse
    $env:READALOUD_NO_DIALOGS = "1"
    $p = Start-Process "$bare\ReadAloud.exe" -PassThru
    $err = Wait-Log "voice load failed" 20
    Check "models-missing error" ($err -match "models folder not found") ($err -split "`n" | Select-Object -First 1)
    $p | Stop-Process -Force -ErrorAction SilentlyContinue
    Remove-Item Env:READALOUD_NO_DIALOGS
    Start-Sleep -Milliseconds 500
    if (Test-Path $data) { Remove-Item $data -Recurse -Force }
}
finally {
    Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 500
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

$fail = 0
foreach ($k in $results.Keys) { $ok, $d = $results[$k]; if (-not $ok) { $fail++ }; "{0,-34} {1,-4} {2}" -f $k, ($(if ($ok) { "ok" } else { "FAIL" })), $d }
if ($fail -eq 0) { "INSTALLER TEST PASS"; exit 0 } else { "INSTALLER TEST FAIL ($fail)"; exit 1 }

