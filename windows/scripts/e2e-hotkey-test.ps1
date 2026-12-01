<#
.SYNOPSIS
  End-to-end test of the tray app: start ReadAloud, select text in Notepad,
  press the global hotkey (Ctrl+Alt+R), confirm it captured + started speaking,
  press it again, confirm it stopped. Uses the app log in %APPDATA%\ReadAloud.
  Plays audio through the speakers for a few seconds.
#>
param(
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64",   # which dev build to test; or pass -Exe
    [string]$Exe = (Join-Path $PSScriptRoot "..\src\ReadAloud\bin\Release\net8.0-windows\win-$Arch\ReadAloud.exe")
)
$ErrorActionPreference = "Stop"
if (-not $env:DOTNET_ROOT -and (Test-Path "$env:LOCALAPPDATA\Microsoft\dotnet\dotnet.exe")) { $env:DOTNET_ROOT = "$env:LOCALAPPDATA\Microsoft\dotnet" }

Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Threading;
public static class Keys2 {
  [StructLayout(LayoutKind.Sequential)] struct KI { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit, Size=40)] struct IN { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KI ki; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, IN[] i, int size);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  static void K(ushort vk, bool up) { var i = new IN { type = 1, ki = new KI { vk = vk, flags = up ? 2u : 0u } }; SendInput(1, new[] { i }, 40); Thread.Sleep(20); }
  static void SafetyCheck() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); string n = ""; try { n = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch {} foreach (var f in new[] { "claude", "node", "WindowsTerminal", "pwsh", "powershell", "OpenConsole", "Code" }) if (string.Equals(n, f, StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException("refusing to send keys to " + n); }
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static void Chord(params ushort[] keys) { SafetyCheck(); foreach (var k in keys) K(k, false); for (int j = keys.Length - 1; j >= 0; j--) K(keys[j], true); }
  public static string Cls(IntPtr h) { var s = new System.Text.StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
}
"@

$log = Join-Path $env:APPDATA "ReadAloud\readaloud.log"
function Wait-Log([string]$pattern, [int]$timeoutSec) {
    $end = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern $pattern -Quiet)) { return (Select-String -Path $log -Pattern $pattern | Select-Object -Last 1).Line }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

Get-Process ReadAloud -ErrorAction SilentlyContinue | Stop-Process -Force
if (Test-Path $log) { Remove-Item $log }
# Save the clipboard so it can be put back afterwards (the test pastes into Notepad).
$clipSaved = New-Object System.Windows.Forms.DataObject
$clipNow = [System.Windows.Forms.Clipboard]::GetDataObject()
if ($clipNow) { foreach ($f in $clipNow.GetFormats($false)) { try { $d = $clipNow.GetData($f, $false); if ($d) { $clipSaved.SetData($f, $false, $d) } } catch {} } }
$app = Start-Process $Exe -PassThru
$results = [ordered]@{}
try {
    $results.registered = Wait-Log "hotkey .* registered|hotkey failed" 10
    $results.ready = Wait-Log "voice ready" 30

    Start-Process notepad.exe
    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt 50 -and $hwnd -eq [IntPtr]::Zero; $i++) {
        Start-Sleep -Milliseconds 300
        $fg = [Keys2]::GetForegroundWindow(); if ([Keys2]::Cls($fg) -eq "Notepad") { $hwnd = $fg }
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw "Notepad did not come to the foreground" }
    Start-Sleep -Milliseconds 800
    $text = "This is the end to end hotkey test. The app should read this sentence aloud. And then a third sentence follows so that speech is still running when we stop it."
    [System.Windows.Forms.Clipboard]::SetText($text)
    [Keys2]::Chord(0x11, 0x56); Start-Sleep -Milliseconds 400   # Ctrl+V
    [Keys2]::Chord(0x11, 0x41); Start-Sleep -Milliseconds 300   # Ctrl+A

    # Make sure the paste landed and the text is selected before pressing the hotkey (the first
    # Notepad launch after login/install can still be initialising when the paste is sent).
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $AE = [System.Windows.Automation.AutomationElement]
    for ($try = 0; $try -lt 3; $try++) {
        $doc = $AE::FromHandle($hwnd).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)))
        $sel = if ($doc) { ($doc.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).GetSelection() | ForEach-Object { $_.GetText(-1) }) -join "" } else { "" }
        if ($sel.Trim() -eq $text) { break }
        $results["retry$try"] = "selection was [$($sel.Trim())], pasting again"
        [System.Windows.Forms.Clipboard]::SetText($text)
        [Keys2]::Chord(0x11, 0x41); [Keys2]::Chord(0x11, 0x56); Start-Sleep -Milliseconds 500; [Keys2]::Chord(0x11, 0x41); Start-Sleep -Milliseconds 300
    }

    [Keys2]::Chord(0x11, 0x12, 0x52)                            # Ctrl+Alt+R -> speak
    $results.captured = Wait-Log "hotkey: captured" 5
    $results.started = Wait-Log "audio started" 10
    Start-Sleep -Seconds 2
    [Keys2]::Chord(0x11, 0x12, 0x52)                            # Ctrl+Alt+R -> stop
    $results.stopped = Wait-Log "hotkey: stopped" 5

    [Keys2]::Chord(0x11, 0x41); [Keys2]::Chord(0x2E)            # clear the text, then close Notepad
    Start-Sleep -Milliseconds 300
    [void][Keys2]::PostMessage($hwnd, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)
}
finally {
    if ($clipSaved.GetFormats().Count -gt 0) { [System.Windows.Forms.Clipboard]::SetDataObject($clipSaved, $true) } else { [System.Windows.Forms.Clipboard]::Clear() }
    Start-Sleep -Milliseconds 500
    if (-not $app.HasExited) { $app | Stop-Process -Force }
}

$results.GetEnumerator() | ForEach-Object { "{0,-10} {1}" -f $_.Key, ($(if ($_.Value) { $_.Value } else { "MISSING" })) }
$ok = $results.registered -match "registered" -and $results.ready -and $results.captured -match "captured (\d{2,}) chars" -and $results.started -and $results.stopped
if ($ok) { "E2E PASS"; exit 0 } else { "E2E FAIL"; exit 1 }
