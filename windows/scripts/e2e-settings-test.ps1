<#
.SYNOPSIS
  End-to-end test of the Settings window in the real tray app:
  record hotkeys and check the inline conflict messages, change speed, save, and confirm the
  new hotkey works in Notepad immediately (no restart) and the old one is released.
  Backs up and restores %APPDATA%\ReadAloud\settings.json. Plays a few seconds of audio.
#>
param(
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64",   # which dev build to test; or pass -Exe
    [string]$Exe = (Join-Path $PSScriptRoot "..\src\ReadAloud\bin\Release\net8.0-windows\win-$Arch\ReadAloud.exe")
)
$ErrorActionPreference = "Stop"
if (-not $env:DOTNET_ROOT -and (Test-Path "$env:LOCALAPPDATA\Microsoft\dotnet\dotnet.exe")) { $env:DOTNET_ROOT = "$env:LOCALAPPDATA\Microsoft\dotnet" }
Add-Type -AssemblyName System.Windows.Forms, UIAutomationClient, UIAutomationTypes
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Threading;
public static class K3 {
  [StructLayout(LayoutKind.Sequential)] struct KI { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit, Size=40)] struct IN { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KI ki; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, IN[] i, int size);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint m, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
  static void K(ushort vk, bool up) { var i = new IN { type = 1, ki = new KI { vk = vk, flags = up ? 2u : 0u } }; SendInput(1, new[] { i }, 40); Thread.Sleep(25); }
  static void SafetyCheck() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); string n = ""; try { n = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch {} foreach (var f in new[] { "claude", "node", "WindowsTerminal", "pwsh", "powershell", "OpenConsole", "Code" }) if (string.Equals(n, f, StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException("refusing to send keys to " + n); }
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static void Chord(params ushort[] keys) { SafetyCheck(); foreach (var k in keys) K(k, false); for (int j = keys.Length - 1; j >= 0; j--) K(keys[j], true); }
  public static string Cls(IntPtr h) { var s = new System.Text.StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  public static bool Free(uint mods, uint vk) { if (!RegisterHotKey(IntPtr.Zero, 0x5151, mods | 0x4000, vk)) return false; UnregisterHotKey(IntPtr.Zero, 0x5151); return true; }
}
"@
$A = [System.Windows.Automation.AutomationElement]
$T = [System.Windows.Automation.TreeScope]
function Cond($prop, $val) { New-Object System.Windows.Automation.PropertyCondition($prop, $val) }

$dir = Join-Path $env:APPDATA "ReadAloud"; $log = Join-Path $dir "readaloud.log"; $settings = Join-Path $dir "settings.json"
$backup = if (Test-Path $settings) { Get-Content $settings -Raw } else { $null }
function Wait-Log([string]$pattern, [int]$timeoutSec) {
    $end = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern $pattern -Quiet)) { return (Select-String -Path $log -Pattern $pattern | Select-Object -Last 1).Line }
        Start-Sleep -Milliseconds 200
    }
    return $null
}
$checks = [ordered]@{}
function Check($name, $ok, $detail) { $checks[$name] = @($ok, $detail) }

Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
New-Item -ItemType Directory -Force $dir | Out-Null
'{ "Hotkey": "Ctrl+Alt+R", "Voice": "kokoro", "KokoroVoice": "af_heart", "Speed": 1.0 }' | Set-Content $settings
if (Test-Path $log) { Remove-Item $log }
# Save the clipboard so it can be put back afterwards (the test pastes into Notepad).
$clipSaved = New-Object System.Windows.Forms.DataObject
$clipNow = [System.Windows.Forms.Clipboard]::GetDataObject()
if ($clipNow) { foreach ($f in $clipNow.GetFormats($false)) { try { $d = $clipNow.GetData($f, $false); if ($d) { $clipSaved.SetData($f, $false, $d) } } catch {} } }
# Saving settings also rewrites the start-with-Windows (Run) entry to this exe when it is on;
# remember it so the user's real entry is put back afterwards.
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$runSaved = (Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud
$app = Start-Process $Exe -ArgumentList "--settings" -PassThru
try {
    Check "voice ready" ([bool](Wait-Log "voice ready" 30)) ""
    $win = $null
    for ($i = 0; $i -lt 40 -and -not $win; $i++) {
        Start-Sleep -Milliseconds 250
        $win = $A::RootElement.FindFirst($T::Children, (Cond $A::NameProperty "ReadAloud settings"))
    }
    if (-not $win) { throw "Settings window did not open" }
    [void][K3]::SetForegroundWindow([IntPtr]$win.Current.NativeWindowHandle)
    $box = $win.FindFirst($T::Descendants, (Cond $A::ControlTypeProperty ([System.Windows.Automation.ControlType]::Edit)))
    $save = $win.FindFirst($T::Descendants, (Cond $A::NameProperty "Save"))
    function Status { ($win.FindAll($T::Descendants, (Cond $A::ControlTypeProperty ([System.Windows.Automation.ControlType]::Text))) |
        ForEach-Object { $_.Current.Name } | Where-Object { $_ -match "⛔|⚠|✓" }) -join " | " }
    function Record([ushort[]]$keys) { $box.SetFocus(); Start-Sleep -Milliseconds 150; [K3]::Chord($keys); Start-Sleep -Milliseconds 400 }

    Record @(0x52)                         # R (no modifier)
    $s = Status; Check "no modifier blocked" (($s -match "no modifier") -and -not $save.Current.IsEnabled) $s
    Record @(0x11, 0x43)                   # Ctrl+C
    $s = Status; Check "Ctrl+C warns, savable" (($s -match "copy") -and $save.Current.IsEnabled) $s
    # (Win+ combos are covered by unit tests: pressing them for real would open shell UI.)
    # hold Ctrl+Alt+Shift+J from "another app" and record it
    [void][K3]::RegisterHotKey([IntPtr]::Zero, 0x4242, 0x4007, 0x4A)
    Record @(0x11, 0x12, 0x10, 0x4A)       # Ctrl+Alt+Shift+J
    $s = Status; Check "taken combo blocked" (($s -match "already taken") -and -not $save.Current.IsEnabled) $s
    [void][K3]::UnregisterHotKey([IntPtr]::Zero, 0x4242)
    Record @(0x11, 0x12, 0x10, 0x4B)       # Ctrl+Alt+Shift+K
    $s = Status; Check "free combo ok" (($s -match "is free") -and $save.Current.IsEnabled) $s

    $slider = $win.FindFirst($T::Descendants, (Cond $A::ControlTypeProperty ([System.Windows.Automation.ControlType]::Slider)))
    $slider.SetFocus(); Start-Sleep -Milliseconds 150
    [K3]::Chord(0x24)                                   # Home -> 0.50x
    for ($i = 0; $i -lt 14; $i++) { [K3]::Chord(0x27) } # Right x14 (step 0.05) -> 1.20x
    Start-Sleep -Milliseconds 200
    $piper = $win.FindFirst($T::Descendants, (Cond $A::NameProperty "Piper (fast, low power)"))
    $piper.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    $save.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $applied = Wait-Log "settings applied" 5
    Check "voice switched live" ([bool](Wait-Log "voice ready: Piper" 15)) "Kokoro -> Piper without restart"
    Check "saved + applied" ($applied -match "hotkey=Ctrl\+Alt\+Shift\+K" -and $applied -match "speed=1\.20") $applied
    $json = Get-Content $settings -Raw | ConvertFrom-Json
    Check "settings.json" ($json.Hotkey -eq "Ctrl+Alt+Shift+K" -and [math]::Abs($json.Speed - 1.2) -lt 0.01) ($json | ConvertTo-Json -Compress)
    Check "old hotkey released" ([K3]::Free(3, 0x52)) "Ctrl+Alt+R free again"
    Check "new hotkey held" (-not [K3]::Free(7, 0x4B)) "Ctrl+Alt+Shift+K held by ReadAloud"

    # use the new hotkey right away in Notepad
    Start-Process notepad.exe
    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt 50 -and $hwnd -eq [IntPtr]::Zero; $i++) {
        Start-Sleep -Milliseconds 300; $fg = [K3]::GetForegroundWindow(); if ([K3]::Cls($fg) -eq "Notepad") { $hwnd = $fg }
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw "Notepad did not come to the foreground" }
    Start-Sleep -Milliseconds 800
    [System.Windows.Forms.Clipboard]::SetText("The new hotkey works without restarting the app, which is the whole point of this test. A second sentence keeps it talking.")
    [K3]::Chord(0x11, 0x56); Start-Sleep -Milliseconds 400; [K3]::Chord(0x11, 0x41); Start-Sleep -Milliseconds 300
    [K3]::Chord(0x11, 0x12, 0x10, 0x4B)
    $cap = Wait-Log "hotkey: captured" 5; $st = Wait-Log "audio started" 10
    Check "new hotkey speaks" ($cap -match "captured \d{2,} chars" -and $st) "$cap / $st"
    Start-Sleep -Seconds 2
    [K3]::Chord(0x11, 0x12, 0x10, 0x4B)
    Check "new hotkey stops" ([bool](Wait-Log "hotkey: stopped" 5)) ""
    [K3]::Chord(0x11, 0x41); [K3]::Chord(0x2E); Start-Sleep -Milliseconds 300
    [void][K3]::PostMessage($hwnd, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
}
finally {
    if ($runSaved) { Set-ItemProperty $runKey -Name ReadAloud -Value $runSaved }
    elseif ((Get-ItemProperty $runKey -ErrorAction SilentlyContinue).ReadAloud) { Remove-ItemProperty $runKey -Name ReadAloud }
    if ($clipSaved.GetFormats().Count -gt 0) { [System.Windows.Forms.Clipboard]::SetDataObject($clipSaved, $true) } else { [System.Windows.Forms.Clipboard]::Clear() }
    Start-Sleep -Milliseconds 500
    if (-not $app.HasExited) { $app | Stop-Process -Force }
    if ($backup) { $backup | Set-Content $settings -NoNewline } else { Remove-Item $settings -ErrorAction SilentlyContinue }
}

$fail = 0
foreach ($k in $checks.Keys) { $ok, $d = $checks[$k]; if (-not $ok) { $fail++ }; "{0,-26} {1}  {2}" -f $k, ($(if ($ok) { "ok" } else { "FAIL" })), $d }
if ($fail -eq 0) { "E2E SETTINGS PASS"; exit 0 } else { "E2E SETTINGS FAIL ($fail)"; exit 1 }
