<#
.SYNOPSIS
  Real-app capture test: for each app, put known text on screen, select it, press the real
  Ctrl+Alt+R (scan-code key events, held like a person would), and check from the app log that
  the captured text matches, which method worked, and the time to first audio.

  Safety rules (this runs on a desktop where other work is going on):
  - Keys are only ever sent after confirming the intended test window (by HWND) is in front, and
    never to Claude / node / terminal windows that the test didn't create.
  - Only processes/windows this script started are closed: browsers and VS Code are killed by the
    PID they were launched with (plus that PID's children); other windows are closed by HWND.
  - Results are appended to bench\capture-results.md after each app; apps already listed there
    are skipped, so a re-run resumes where it stopped.
  - The clipboard is restored at the end.

.EXAMPLE
  .\scripts\app-capture-test.ps1
  .\scripts\app-capture-test.ps1 -Apps Notepad,Edge -Fresh
#>
param(
    [string[]]$Apps = @("Notepad", "Edge", "Chrome", "Chrome-LongHold", "EdgePdf", "VSCode", "Word", "Explorer", "Terminal", "Console"),
    [ValidateSet("arm64", "x64")][string]$Arch = "arm64",   # which dev build to test; or pass -Exe
    [string]$Exe = (Join-Path $PSScriptRoot "..\src\ReadAloud\bin\Release\net8.0-windows\win-$Arch\ReadAloud.exe"),
    [string]$Results = (Join-Path $PSScriptRoot "..\capture-results.md"),
    [switch]$Fresh,
    [string]$ShotDir   # if set, saves a screenshot of each test window just before the hotkey
)
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
if (-not $env:DOTNET_ROOT -and (Test-Path "$env:LOCALAPPDATA\Microsoft\dotnet\dotnet.exe")) { $env:DOTNET_ROOT = "$env:LOCALAPPDATA\Microsoft\dotnet" }
Add-Type -AssemblyName System.Windows.Forms, UIAutomationClient, UIAutomationTypes
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Threading; using System.Text; using System.Diagnostics;
public static class KX {
  [StructLayout(LayoutKind.Sequential)] struct KI { public ushort vk, scan; public uint flags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit, Size=40)] struct IN { [FieldOffset(0)] public uint type; [FieldOffset(8)] public KI ki; }
  [DllImport("user32.dll")] static extern uint SendInput(uint n, IN[] i, int size);
  [DllImport("user32.dll")] static extern uint MapVirtualKey(uint c, uint t);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();

  static readonly string[] Forbidden = { "claude", "node", "Claude", "WindowsTerminal", "pwsh", "powershell", "OpenConsole", "Code - Insiders" };
  public static string ProcOf(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); try { return Process.GetProcessById((int)pid).ProcessName; } catch { return "?"; } }
  public static int PidOf(IntPtr h) { uint pid; GetWindowThreadProcessId(h, out pid); return (int)pid; }
  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  public static string Title(IntPtr h) { var s = new StringBuilder(512); GetWindowText(h, s, 512); return s.ToString(); }

  // Windows created by tests: only these may receive keys even if their process is a terminal.
  public static System.Collections.Generic.HashSet<IntPtr> TestWindows = new System.Collections.Generic.HashSet<IntPtr>();

  static void Guard(IntPtr target) {
    IntPtr fg = GetForegroundWindow();
    if (fg != target) throw new InvalidOperationException("foreground is not the test window (" + ProcOf(fg) + "/" + Cls(fg) + "); not sending keys");
    if (!TestWindows.Contains(target)) {
      string p = ProcOf(target);
      foreach (var f in Forbidden) if (string.Equals(p, f, StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException("refusing to send keys to " + p);
    }
  }
  static void K(ushort vk, bool up) {
    ushort sc = (ushort)MapVirtualKey(vk, 0);
    bool ext = vk == 0x2D || vk == 0x2E || (vk >= 0x21 && vk <= 0x28);
    var i = new IN { type = 1, ki = new KI { vk = vk, scan = sc, flags = 8u | (up ? 2u : 0u) | (ext ? 1u : 0u) } };
    SendInput(1, new[] { i }, 40); Thread.Sleep(20);
  }
  public static void ChordTo(IntPtr target, params ushort[] keys) { Guard(target); foreach (var k in keys) K(k, false); for (int j = keys.Length - 1; j >= 0; j--) K(keys[j], true); }
  // Press Ctrl+Alt+R like a person: modifiers down, R down, hold, release R, then modifiers.
  public static void HotkeyTo(IntPtr target, int holdMs) { Guard(target); K(0x11,false); K(0x12,false); K(0x52,false); Thread.Sleep(holdMs); K(0x52,true); Thread.Sleep(40); K(0x12,true); K(0x11,true); }

  // Bring h to the front and confirm it is really the foreground window.
  public static bool Focus(IntPtr h) {
    // Already in front: send nothing (any key press, even an unassigned one, clears a terminal selection).
    if (GetForegroundWindow() == h) return true;
    for (int attempt = 0; attempt < 3; attempt++) {
      var i = new IN { type = 1, ki = new KI { vk = 0xE8 } }; SendInput(1, new[] { i }, 40);
      i.ki.flags = 2; SendInput(1, new[] { i }, 40);
      if (IsIconic(h)) ShowWindow(h, 9);
      uint pid; uint fgThread = GetWindowThreadProcessId(GetForegroundWindow(), out pid);
      uint me = GetCurrentThreadId();
      AttachThreadInput(me, fgThread, true); BringWindowToTop(h); SetForegroundWindow(h); AttachThreadInput(me, fgThread, false);
      for (int k = 0; k < 15; k++) { if (GetForegroundWindow() == h) { Thread.Sleep(250); return true; } Thread.Sleep(100); }
    }
    return false;
  }
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, uint d, IntPtr e);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  // Drag-select with the mouse from (x1,y) to (x2,y) inside the test window (screen pixels).
  public static void DragTo(IntPtr target, int x1, int y, int x2) {
    Guard(target);
    SetCursorPos(x1, y); Thread.Sleep(80);
    mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); Thread.Sleep(80);   // left down
    for (int i = 1; i <= 10; i++) { SetCursorPos(x1 + (x2 - x1) * i / 10, y); Thread.Sleep(25); }
    mouse_event(0x0004, 0, 0, 0, IntPtr.Zero); Thread.Sleep(150);  // left up
  }
  [StructLayout(LayoutKind.Sequential)] struct RC { public int L, T, R, B; }
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RC r);
  public static int[] Rect(IntPtr h) { RC r; GetWindowRect(h, out r); return new[] { r.L, r.T, r.R, r.B }; }
  public static System.Collections.Generic.List<IntPtr> Visible() {
    var list = new System.Collections.Generic.List<IntPtr>();
    EnumWindows((h, l) => { if (IsWindowVisible(h)) list.Add(h); return true; }, IntPtr.Zero);
    return list;
  }
}
"@

[void][KX]::SetProcessDPIAware()
$A = [System.Windows.Automation.AutomationElement]
$T = [System.Windows.Automation.TreeScope]
$work = Join-Path $env:TEMP ("ra_apps_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
$log = Join-Path $env:APPDATA "ReadAloud\readaloud.log"
$para = "ReadAloud capture test paragraph. The quick brown fox jumps over the lazy dog, and then it reads this sentence aloud."
$pageTitle = "RA-TESTPAGE-7f3"
$protectedNames = '^(claude|node|WindowsTerminal|pwsh|powershell|OpenConsole|explorer|ReadAloud)(\.exe)?$'

# ---------- clipboard backup (restored at the end) ----------
$clipBackup = [System.Windows.Forms.Clipboard]::GetDataObject()
$clipCopy = New-Object System.Windows.Forms.DataObject
if ($clipBackup) { foreach ($f in $clipBackup.GetFormats($false)) { try { $d = $clipBackup.GetData($f, $false); if ($d) { $clipCopy.SetData($f, $false, $d) } } catch {} } }

# ---------- test files ----------
$html = Join-Path $work "page.html"
@"
<!doctype html><html><head><meta charset="utf-8"><title>$pageTitle</title></head>
<body style="font:20px Segoe UI;margin:40px"><p id="p">$para</p>
<script>window.onload=function(){var s=window.getSelection();s.removeAllRanges();var r=document.createRange();r.selectNodeContents(document.getElementById('p'));s.addRange(r);};</script>
</body></html>
"@ | Set-Content $html -Encoding utf8
$htmlNoJs = Join-Path $work "pdfsrc.html"
"<!doctype html><html><head><meta charset='utf-8'><title>t</title></head><body style='font:20px Segoe UI'><p>$para</p></body></html>" | Set-Content $htmlNoJs -Encoding utf8
$txt = Join-Path $work "ra-vscode-test.txt"; Set-Content $txt $para -NoNewline -Encoding utf8
$edge = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
$chrome = "$env:ProgramFiles\Google\Chrome\Application\chrome.exe"
$code = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe"

function Save-Shot([IntPtr]$h, [string]$path) {
    Add-Type -AssemblyName System.Drawing
    $r = [KX]::Rect($h); $w = $r[2] - $r[0]; $ht = $r[3] - $r[1]
    $bmp = New-Object System.Drawing.Bitmap $w, $ht
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($r[0], $r[1], 0, 0, $bmp.Size)
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()
}
# Terminals don't support TextPattern.FindText: walk the buffer line by line instead and return
# a range covering exactly $text.
function Find-LineRange($tp, [string]$text) {
    $r = $tp.DocumentRange.Clone()
    $r.MoveEndpointByRange([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, $r, [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start)
    for ($i = 0; $i -lt 400; $i++) {
        $l = $r.Clone(); $l.ExpandToEnclosingUnit([System.Windows.Automation.Text.TextUnit]::Line)
        $t = $l.GetText(-1)
        $idx = $t.IndexOf($text)
        if ($idx -ge 0) {
            $l.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start, [System.Windows.Automation.Text.TextUnit]::Character, $idx) | Out-Null
            $l.MoveEndpointByRange([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, $l, [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start)
            $l.MoveEndpointByUnit([System.Windows.Automation.Text.TextPatternRangeEndpoint]::End, [System.Windows.Automation.Text.TextUnit]::Character, $text.Length) | Out-Null
            return $l
        }
        if ($r.Move([System.Windows.Automation.Text.TextUnit]::Line, 1) -eq 0) { break }
    }
    throw "line not found in terminal buffer"
}
function Focus-Or-Throw([IntPtr]$h) { if (-not [KX]::Focus($h)) { throw "couldn't bring the test window to the front; no keys sent" } }
# A visible window that didn't exist before $before, matching the predicate.
function Wait-NewWindow($before, [scriptblock]$match, [int]$sec = 30) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) {
        foreach ($h in [KX]::Visible()) { if (-not $before.Contains($h) -and (& $match $h)) { [void][KX]::TestWindows.Add($h); return $h } }
        Start-Sleep -Milliseconds 300
    }
    throw "test window did not appear"
}
function Snapshot { $s = New-Object 'System.Collections.Generic.HashSet[IntPtr]'; foreach ($h in [KX]::Visible()) { [void]$s.Add($h) }; , $s }
# Kill a process this script started, plus its descendants. Never protected processes.
function Kill-Tree([int]$rootPid) {
    if ($rootPid -le 0) { return }
    $all = Get-CimInstance Win32_Process
    $ids = New-Object System.Collections.Generic.List[int]; $ids.Add($rootPid)
    for ($i = 0; $i -lt $ids.Count; $i++) { $all | Where-Object { $_.ParentProcessId -eq $ids[$i] } | ForEach-Object { $ids.Add([int]$_.ProcessId) } }
    foreach ($id in $ids) {
        $p = $all | Where-Object ProcessId -eq $id
        if ($p -and $p.Name -notmatch $protectedNames) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    }
}
function Log-Lines { if (Test-Path $log) { @(Get-Content $log) } else { @() } }
function Wait-NewLog([int]$from, [string]$pattern, [int]$sec) {
    $end = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $end) {
        $lines = Log-Lines
        if ($lines.Count -gt $from) { $m = $lines[$from..($lines.Count - 1)] | Where-Object { $_ -match $pattern } | Select-Object -Last 1; if ($m) { return $m } }
        Start-Sleep -Milliseconds 150
    }
    return $null
}
function Norm([string]$s) { ($s -replace '⏎', ' ' -replace '\s+', ' ').Trim() }

# ---------- cases: each returns @{ hwnd; expected; cleanup } with the text selected ----------
$cases = [ordered]@{
    "Notepad" = {
        $before = Snapshot
        Start-Process notepad.exe
        $h = Wait-NewWindow $before { param($w) [KX]::Cls($w) -eq "Notepad" }
        Start-Sleep -Milliseconds 800
        $doc = $A::FromHandle($h).FindFirst($T::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)))
        $doc.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($para)
        $doc.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.Select()
        $npid = [KX]::PidOf($h)
        @{ hwnd = $h; expected = $para; cleanup = {
            $doc.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue(""); Start-Sleep -Milliseconds 300
            (Get-Process -Id $npid -ErrorAction SilentlyContinue) | ForEach-Object { if ($_.ProcessName -eq "Notepad") { [void]$_.CloseMainWindow() } }
        }.GetNewClosure() }
    }
    "Edge" = {
        $prof = Join-Path $work "edge"; $before = Snapshot
        $p = Start-Process $edge "--user-data-dir=`"$prof`" --no-first-run --no-default-browser-check --new-window `"file:///$($html -replace '\\','/')`"" -PassThru
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).StartsWith($pageTitle) }
        Start-Sleep -Seconds 2
        @{ hwnd = $h; expected = $para; killPid = $p.Id }
    }
    "Chrome" = {
        $prof = Join-Path $work "chrome"; $before = Snapshot
        $p = Start-Process $chrome "--user-data-dir=`"$prof`" --no-first-run --no-default-browser-check --new-window `"file:///$($html -replace '\\','/')`"" -PassThru
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).StartsWith($pageTitle) }
        Start-Sleep -Seconds 2
        @{ hwnd = $h; expected = $para; killPid = $p.Id }
    }
    "EdgePdf" = {
        $prof = Join-Path $work "edgepdf"; $pdf = Join-Path $work "ra-test.pdf"
        $hp = Start-Process $edge "--headless --disable-gpu --user-data-dir=`"$prof-h`" --no-pdf-header-footer --print-to-pdf=`"$pdf`" `"file:///$($htmlNoJs -replace '\\','/')`"" -PassThru
        [void]$hp.WaitForExit(30000); Kill-Tree $hp.Id
        if (-not (Test-Path $pdf)) { throw "PDF not created" }
        $before = Snapshot
        $p = Start-Process $edge "--user-data-dir=`"$prof`" --no-first-run --no-default-browser-check --new-window `"file:///$($pdf -replace '\\','/')`"" -PassThru
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).StartsWith("ra-test.pdf") }
        Start-Sleep -Seconds 3
        Focus-Or-Throw $h; [KX]::ChordTo($h, 0x11, 0x41); Start-Sleep -Milliseconds 500   # Ctrl+A in the PDF viewer
        @{ hwnd = $h; expected = $para; killPid = $p.Id }
    }
    "VSCode" = {
        $prof = Join-Path $work "vscode"
        # Fresh profile: skip the welcome page and the Copilot sign-in dialog.
        New-Item -ItemType Directory -Force (Join-Path $prof "User") | Out-Null
        '{ "workbench.startupEditor": "none", "chat.disableAIFeatures": true, "workbench.tips.enabled": false }' | Set-Content (Join-Path $prof "User\settings.json")
        $before = Snapshot
        $p = Start-Process $code "--user-data-dir `"$prof`" --extensions-dir `"$prof-ext`" --disable-workspace-trust --new-window `"$txt`"" -PassThru
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).Contains("ra-vscode-test.txt") } 60
        Start-Sleep -Seconds 4
        Focus-Or-Throw $h
        [KX]::ChordTo($h, 0x1B); Start-Sleep -Milliseconds 300            # Esc: dismiss any first-run dialog
        [KX]::ChordTo($h, 0x11, 0x31); Start-Sleep -Milliseconds 300      # Ctrl+1: focus the editor
        [KX]::ChordTo($h, 0x11, 0x41); Start-Sleep -Milliseconds 400      # Ctrl+A
        @{ hwnd = $h; expected = $para; killPid = [KX]::PidOf($h) }
    }
    "Word" = {
        # Open a .docx read-only (works with a view-only Microsoft 365 Basic licence too).
        $docx = Join-Path $work "ra-word-test.docx"
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::Open($docx, "Create")
        $parts = @{
            "[Content_Types].xml" = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>'
            "_rels/.rels" = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>'
            "word/document.xml" = "<?xml version=`"1.0`" encoding=`"UTF-8`"?><w:document xmlns:w=`"http://schemas.openxmlformats.org/wordprocessingml/2006/main`"><w:body><w:p><w:r><w:t>$para</w:t></w:r></w:p></w:body></w:document>"
        }
        foreach ($k in $parts.Keys) { $e = $z.CreateEntry($k); $sw = New-Object IO.StreamWriter($e.Open()); $sw.Write($parts[$k]); $sw.Dispose() }
        $z.Dispose()
        $wasRunning = [bool](Get-Process WINWORD -ErrorAction SilentlyContinue)
        $before = Snapshot
        $word = New-Object -ComObject Word.Application
        $word.Visible = $true
        $doc = $word.Documents.Open($docx, $false, $true)   # ConfirmConversions=false, ReadOnly=true
        $h = Wait-NewWindow $before { param($w) [KX]::Cls($w) -eq "OpusApp" }
        Start-Sleep -Seconds 2
        $doc.Paragraphs(1).Range.Select()
        $word.Activate()
        Start-Sleep -Milliseconds 500
        @{ hwnd = $h; expected = $para; cleanup = {
            try { $doc.Close(0) } catch {}
            if (-not $wasRunning) { try { $word.Quit(0) } catch {} }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($word)
        }.GetNewClosure() }
    }
    "Explorer" = {
        $dir = Join-Path $work "explorer"; New-Item -ItemType Directory $dir | Out-Null
        $name = "ReadAloud test file name"
        Set-Content (Join-Path $dir "$name.txt") "x"
        $shell = New-Object -ComObject Shell.Application
        $before = Snapshot
        $shell.Open($dir)
        $h = Wait-NewWindow $before { param($w) [KX]::Cls($w) -eq "CabinetWClass" }
        $win = $null
        for ($i = 0; $i -lt 20 -and -not $win; $i++) { foreach ($w in $shell.Windows()) { try { if ([IntPtr]$w.HWND -eq $h) { $win = $w } } catch {} }; if (-not $win) { Start-Sleep -Milliseconds 300 } }
        if (-not $win) { throw "explorer window object not found" }
        Start-Sleep -Seconds 1
        $item = $win.Document.Folder.ParseName("$name.txt")
        Focus-Or-Throw $h
        $win.Document.SelectItem($item, 1 + 4 + 8 + 16)
        Start-Sleep -Milliseconds 400
        [KX]::ChordTo($h, 0x71); Start-Sleep -Milliseconds 600   # F2: rename box with the name selected
        @{ hwnd = $h; expected = $name; cleanup = {
            if ([KX]::Focus($h)) { try { [KX]::ChordTo($h, 0x1B) } catch {} ; Start-Sleep -Milliseconds 300 }
            $win.Quit()
        }.GetNewClosure() }
    }
    "Terminal" = {
        $line = "ReadAloud terminal test line, select me please"
        $before = Snapshot
        Start-Process wt.exe "-w new --title RATESTWT powershell -NoLogo -NoExit -Command `"Write-Output '$line'`""
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).Contains("RATESTWT") }
        try {
            Start-Sleep -Seconds 3
            $el = $A::FromHandle($h).FindFirst($T::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ClassNameProperty, "TermControl")))
            $rng = Find-LineRange $el.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern) $line
            # Terminal ignores UIA Select(): use its keyboard mark mode instead (Ctrl+Shift+M starts at
            # the prompt; Up moves to the output line; Home, then Shift+End selects it).
            Focus-Or-Throw $h
            [KX]::ChordTo($h, 0x11, 0x10, 0x4D); Start-Sleep -Milliseconds 300
            [KX]::ChordTo($h, 0x26); [KX]::ChordTo($h, 0x24); [KX]::ChordTo($h, 0x10, 0x23); Start-Sleep -Milliseconds 400
        } catch { [void][KX]::PostMessage($h, 0x10, [IntPtr]::Zero, [IntPtr]::Zero); throw }
        # close only our own window (WindowsTerminal hosts other windows in the same process)
        @{ hwnd = $h; expected = $line; cleanup = { [void][KX]::PostMessage($h, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }.GetNewClosure() }
    }
    "Console" = {
        $line = "ReadAloud console test line, select me please"
        $before = Snapshot
        $p = Start-Process conhost.exe "cmd.exe /k title RATESTCON&echo $line" -PassThru
        $h = Wait-NewWindow $before { param($w) [KX]::Title($w).Contains("RATESTCON") }
        Start-Sleep -Seconds 2
        $el = $A::FromHandle($h).FindFirst($T::Subtree, (New-Object System.Windows.Automation.PropertyCondition($A::IsTextPatternAvailableProperty, $true)))
        $rng = $el.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.FindText($line, $false, $false)
        Focus-Or-Throw $h; $rng.Select(); Start-Sleep -Milliseconds 400
        @{ hwnd = $h; expected = $line; killPid = $p.Id }
    }
}
$cases["Chrome-LongHold"] = $cases["Chrome"]   # same page; hotkey held 1.5 s (forces the modifier-release path)

# ---------- results file ----------
if ($Fresh -or -not (Test-Path $Results)) {
    @"
# Selection capture: per-app results

Machine: Snapdragon X Zenbook A14, Windows 11 ARM64. Hotkey Ctrl+Alt+R pressed as real key events
(scan codes, held ~120 ms unless noted). "Capture" = time from hotkey to text; "TTFA" = time to
first audio. Text must match the selection exactly (whitespace-normalised).

| App | Result | Method | Capture ms | TTFA s | Details |
|---|---|---|---|---|---|
"@ | Set-Content $Results -Encoding utf8
}
$done = (Get-Content $Results) | Where-Object { $_ -match '^\| (\S+) \| ok \|' } | ForEach-Object { ($_ -split '\|')[1].Trim() }   # failed apps are retried

# ---------- run ----------
Get-Process ReadAloud -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "*ReadAloud*" } | Stop-Process -Force
Start-Sleep -Milliseconds 500
$logStart = (Log-Lines).Count
$env:READALOUD_LOG_TEXT = "1"
$app = Start-Process $Exe -PassThru
Remove-Item Env:READALOUD_LOG_TEXT
try {
    if (-not (Wait-NewLog $logStart "voice ready" 40)) { throw "ReadAloud didn't start" }
    foreach ($name in $Apps) {
        if (-not $cases.Contains($name)) { continue }
        if ($done -contains $name) { Write-Host "$name already in results, skipping"; continue }
        $row = [ordered]@{ App = $name; Result = "FAIL"; Method = ""; CaptureMs = ""; TTFA = ""; Detail = "" }
        $ctx = $null
        try {
            $ctx = & $cases[$name]
            Focus-Or-Throw $ctx.hwnd
            if ($ShotDir) { Save-Shot $ctx.hwnd (Join-Path $ShotDir "$name.png") }
            $from = (Log-Lines).Count
            [KX]::HotkeyTo($ctx.hwnd, $(if ($name -eq "Chrome-LongHold") { 1500 } else { 120 }))
            $cap = Wait-NewLog $from "hotkey: captured" 10
            $txtLine = Wait-NewLog $from "captured text:" 2
            $started = Wait-NewLog $from "audio started" 10
            if ($started) {
                Start-Sleep -Milliseconds 800
                if ([KX]::Focus($ctx.hwnd)) { [KX]::HotkeyTo($ctx.hwnd, 80); [void](Wait-NewLog $from "hotkey: stopped" 5) }
            }
            if ($cap -match "via (\w+) in (\d+) ms") { $row.Method = $Matches[1]; $row.CaptureMs = $Matches[2] }
            if ($started -match "first audio ([\d.]+)s") { $row.TTFA = $Matches[1] }
            $got = if ($txtLine) { Norm(($txtLine -split "captured text: ", 2)[1]) } else { "" }
            $ok = ($got -eq (Norm $ctx.expected)) -and $started
            $row.Result = $(if ($ok) { "ok" } else { "FAIL" })
            $row.Detail = $(if ($cap -match '\(app: (.*)\)$') { $Matches[1] } else { "$cap" })
            if (-not $ok) { $row.Detail = "got [$got]; " + $row.Detail }
        }
        catch { $row.Detail = "error: $($_.Exception.Message)" }
        finally {
            if ($ctx -and $ctx.cleanup) { try { & $ctx.cleanup } catch { Write-Host "cleanup: $($_.Exception.Message)" } }
            if ($ctx -and $ctx.killPid) { Kill-Tree $ctx.killPid }
            Start-Sleep -Milliseconds 800
        }
        $line = "| {0} | {1} | {2} | {3} | {4} | {5} |" -f $row.App, $row.Result, $row.Method, $row.CaptureMs, $row.TTFA, ($row.Detail -replace '\|', '/')
        Add-Content $Results $line -Encoding utf8
        Write-Host $line
    }
}
finally {
    if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
    if ($clipCopy.GetFormats().Count -gt 0) { [System.Windows.Forms.Clipboard]::SetDataObject($clipCopy, $true) }
    Start-Sleep -Milliseconds 500
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

