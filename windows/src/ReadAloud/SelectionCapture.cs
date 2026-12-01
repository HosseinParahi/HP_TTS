using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Automation;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

/// <summary>
/// Gets the selected text in the foreground app.
///
/// Strategy depends on the app:
/// - Chromium / Electron / Firefox / Office: clipboard first (they only expose UIA text when a
///   screen reader is detected), UIA last.
/// - Terminals: UIA first, then Ctrl+Insert (never Ctrl+C, which would interrupt the shell).
/// - Everything else: UIA TextPattern first, then the clipboard.
/// The clipboard path waits for the hotkey's modifiers to be released (or releases them),
/// sends Ctrl+C with scan codes, waits for GetClipboardSequenceNumber to change, retries with
/// WM_COPY and Ctrl+Insert, and restores the previous clipboard contents.
/// Elevated target windows can't receive our input (UIPI); that is detected and reported.
/// </summary>
public static class SelectionCapture
{
    public enum Method { None, UiAutomation, Clipboard, Blocked }

    public sealed record Attempt(string Name, string Result, long Ms);

    public sealed class Result
    {
        public string? Text { get; init; }
        public Method Method { get; init; }
        public string App { get; init; } = "";
        public string WindowClass { get; init; } = "";
        public string? BlockedReason { get; init; }
        public List<Attempt> Attempts { get; } = new();
        public long TotalMs { get; set; }
        public string Summary =>
            string.Join(" ", Attempts.Select(a => $"{a.Name}={a.Result}({a.Ms}ms)"));
    }

    public enum AppKind { Default, ClipboardFirst, Terminal }

    /// <summary>What the last capture tried, for the log.</summary>
    public static string LastDiagnostics { get; private set; } = "";

    // ---------------------------------------------------------------- classification

    private static readonly string[] ClipboardFirstClasses =
    {
        "Chrome_WidgetWin_",   // Chrome, Edge, Electron (Claude, VS Code, Teams, Slack…), WebView2 apps
        "MozillaWindowClass",  // Firefox, Thunderbird
        "OpusApp",             // Word
        "rctrl_renwnd32",      // classic Outlook
        "XLMAIN", "PPTFrameClass", "Framework::CFrame", // Excel, PowerPoint, OneNote
        "AcrobatSDIWindow",    // Acrobat
    };

    private static readonly string[] TerminalClasses = { "CASCADIA_HOSTING_WINDOW_CLASS", "ConsoleWindowClass", "PseudoConsoleWindow" };
    private static readonly string[] TerminalProcesses = { "WindowsTerminal", "OpenConsole", "conhost", "wezterm-gui", "alacritty", "mintty", "Tabby" };

    public static AppKind Classify(string windowClass, string process)
    {
        if (TerminalClasses.Contains(windowClass) || TerminalProcesses.Contains(process, StringComparer.OrdinalIgnoreCase))
            return AppKind.Terminal;
        if (ClipboardFirstClasses.Any(c => windowClass.StartsWith(c, StringComparison.Ordinal)))
            return AppKind.ClipboardFirst;
        return AppKind.Default;
    }

    /// <summary>The ordered list of methods to try for an app kind.</summary>
    public static string[] Plan(AppKind kind) => kind switch
    {
        AppKind.ClipboardFirst => new[] { "ctrl+c", "ctrl+insert", "uia" },
        AppKind.Terminal => new[] { "uia", "ctrl+insert" },
        _ => new[] { "uia", "ctrl+c", "wm_copy", "ctrl+insert" },
    };

    // ---------------------------------------------------------------- capture

    /// <summary>
    /// Captures the selection in the foreground app. Must run on an STA thread (the WinForms UI
    /// thread); call <see cref="SuppressMenuActivation"/> as soon as the hotkey fires.
    /// </summary>
    public static Result Capture(ushort hotkeyVk = 0)
    {
        var total = Stopwatch.StartNew();
        IntPtr fg = GetForegroundWindow();
        string cls = ClassOf(fg);
        uint tid = GetWindowThreadProcessId(fg, out uint pid);
        string proc = ProcessName(pid);
        var focus = FocusWindow(tid);

        if (IsMoreElevatedThanUs(pid))
        {
            var blocked = new Result
            {
                Method = Method.Blocked, App = proc, WindowClass = cls,
                BlockedReason = $"{proc} is running as administrator, so Windows doesn't let ReadAloud read from it.",
            };
            blocked.Attempts.Add(new("uipi", "elevated-target", 0));
            blocked.TotalMs = total.ElapsedMilliseconds;
            LastDiagnostics = blocked.Summary;
            return blocked;
        }

        var result = new Result { App = proc, WindowClass = cls };
        var kind = Classify(cls, proc);
        // Stop the later release of Alt/Win from focusing the app's menu bar. Not in terminals:
        // any key press, even an unassigned one, clears a terminal's selection.
        if (kind != AppKind.Terminal) SuppressMenuActivation();
        var plan = Plan(kind);
        string? found = null;
        string foundStep = "";
        for (int i = 0; i < plan.Length && found == null; i++)
        {
            if (plan[i] == "uia")
            {
                var sw = Stopwatch.StartNew();
                var (text, outcome) = TryUiAutomationDetailed(focus, TimeSpan.FromMilliseconds(kind == AppKind.Default ? 1200 : 800));
                result.Attempts.Add(new("uia", outcome, sw.ElapsedMilliseconds));
                if (!string.IsNullOrWhiteSpace(text)) { found = text; foundStep = "uia"; }
                continue;
            }
            // A run of clipboard steps shares one save/restore of the user's clipboard.
            int j = i;
            while (j < plan.Length && plan[j] != "uia") j++;
            var steps = plan[i..j];
            i = j - 1;
            var (clipText, clipStep, attempts) = RunClipboardSteps(steps, focus, hotkeyVk, kind != AppKind.Terminal);
            result.Attempts.AddRange(attempts);
            if (!string.IsNullOrWhiteSpace(clipText)) { found = clipText; foundStep = clipStep; }
        }
        if (found != null)
        {
            var done = new Result
            {
                Text = found, App = proc, WindowClass = cls,
                Method = foundStep == "uia" ? Method.UiAutomation : Method.Clipboard,
            };
            done.Attempts.AddRange(result.Attempts);
            result = done;
        }
        result.TotalMs = total.ElapsedMilliseconds;
        LastDiagnostics = result.Summary;
        return result;
    }

    /// <summary>Back-compat wrapper.</summary>
    public static (string? text, Method method) Capture(bool allowUia, bool allowClipboard)
    {
        var r = Capture();
        return (r.Text, r.Method);
    }

    /// <summary>
    /// Sends an unassigned key (VK 0xE8) so that releasing the hotkey's Alt or Win key afterwards
    /// isn't treated as a lone Alt/Win tap, which would focus the app's menu bar or open Start.
    /// </summary>
    public static void SuppressMenuActivation()
    {
        if (IsDown(VK_MENU) || IsDown(VK_LWIN) || IsDown(VK_RWIN))
            SendInput(2, new[] { KeyVk(0xE8, false), KeyVk(0xE8, true) }, Marshal.SizeOf<INPUT>());
    }

    // ---------------------------------------------------------------- UI Automation

    public static string? TryUiAutomation(TimeSpan timeout) =>
        TryUiAutomationDetailed(FocusWindow(GetWindowThreadProcessId(GetForegroundWindow(), out _)), timeout).text;

    private static (string? text, string outcome) TryUiAutomationDetailed(IntPtr focusHwnd, TimeSpan timeout)
    {
        string? result = null;
        string diag = "";
        var t = new Thread(() =>
        {
            var candidates = new List<(string name, Func<AutomationElement?> get)>
            {
                ("focus", () => AutomationElement.FocusedElement),
                ("hwnd", () => focusHwnd != IntPtr.Zero ? AutomationElement.FromHandle(focusHwnd) : null),
            };
            foreach (var (name, get) in candidates)
            {
                try
                {
                    var el = get();
                    if (el == null) { diag += $"{name}:none,"; continue; }
                    if (el.TryGetCurrentPattern(TextPattern.Pattern, out object p) && p is TextPattern tp)
                    {
                        var text = string.Concat(tp.GetSelection().Select(r => r.GetText(-1)));
                        diag += $"{name}:{(string.IsNullOrWhiteSpace(text) ? "empty" : text.Length.ToString())},";
                        if (!string.IsNullOrWhiteSpace(text)) { result = text; return; }
                    }
                    else diag += $"{name}:no-textpattern,";
                }
                catch (Exception ex) { diag += $"{name}:{ex.GetType().Name},"; }
            }
        }) { IsBackground = true };
        t.SetApartmentState(ApartmentState.MTA);
        t.Start();
        bool done = t.Join(timeout);
        return done ? (result, diag.TrimEnd(',')) : (null, "timeout");
    }

    // ---------------------------------------------------------------- clipboard

    /// <summary>
    /// Runs the clipboard steps on a short-lived STA thread. Restoring the clipboard makes that
    /// thread the clipboard owner; when it exits, ownership is released. If our long-lived UI
    /// thread owned it instead, the next app's copy (EmptyClipboard → WM_DESTROYCLIPBOARD to the
    /// owner) would block on our busy thread and the copy would never land (seen in Chrome,
    /// Edge's PDF viewer and VS Code on the second capture).
    /// </summary>
    private static (string? text, string step, List<Attempt> attempts) RunClipboardSteps(
        string[] steps, IntPtr focus, ushort hotkeyVk, bool maskAlt)
    {
        string? text = null; string step = ""; var attempts = new List<Attempt>();
        var t = new Thread(() =>
        {
            using var clip = ClipboardSession.Begin(hotkeyVk, maskAlt);
            foreach (var s in steps)
            {
                var sw = Stopwatch.StartNew();
                var (got, outcome) = s switch
                {
                    "ctrl+c" => clip.Copy(() => SendChordScan(VK_CONTROL, 0x43), 800),
                    "ctrl+insert" => clip.Copy(() => SendChordScan(VK_CONTROL, VK_INSERT), 500),
                    "wm_copy" => focus != IntPtr.Zero
                        ? clip.Copy(() => SendMessageTimeout(focus, WM_COPY, IntPtr.Zero, IntPtr.Zero, SMTO_ABORTIFHUNG, 300, out _), 300)
                        : (null, "no-focus-window"),
                    _ => ((string?)null, "unknown"),
                };
                attempts.Add(new(s, outcome, sw.ElapsedMilliseconds));
                if (!string.IsNullOrWhiteSpace(got)) { text = got; step = s; break; }
            }
        }) { IsBackground = true };
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join();
        return (text, step, attempts);
    }

    /// <summary>Back-compat: one Ctrl+C round trip with restore.</summary>
    public static string? TryClipboard()
    {
        return RunClipboardSteps(new[] { "ctrl+c" }, IntPtr.Zero, 0, true).text;
    }

    /// <summary>Saves the clipboard, releases held modifiers, runs copy commands, restores the clipboard.</summary>
    private sealed class ClipboardSession : IDisposable
    {
        private readonly WinForms.DataObject? _saved;
        private readonly bool _hadData;

        private ClipboardSession(WinForms.DataObject? saved, bool hadData) { _saved = saved; _hadData = hadData; }

        public static ClipboardSession Begin(ushort hotkeyVk = 0, bool maskAlt = true)
        {
            ReleaseModifiers(TimeSpan.FromMilliseconds(2000), hotkeyVk, maskAlt);
            var saved = SaveClipboard(out bool hadData);
            return new ClipboardSession(saved, hadData);
        }

        public (string? text, string outcome) Copy(Action sendCopy, int waitMs)
        {
            uint seq = GetClipboardSequenceNumber();
            sendCopy();
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < waitMs)
            {
                if (GetClipboardSequenceNumber() != seq)
                {
                    Thread.Sleep(40); // let the source app finish writing all formats
                    string? text = Retry(() => WinForms.Clipboard.ContainsText() ? WinForms.Clipboard.GetText() : null);
                    if (string.IsNullOrWhiteSpace(text)) return (null, "copied-no-text");
                    return (text, text.Length.ToString());
                }
                Thread.Sleep(10);
            }
            // Diagnostics for the log: did the keys go where we think, and who owns the clipboard?
            GetWindowThreadProcessId(GetClipboardOwner(), out uint ownerPid);
            GetWindowThreadProcessId(GetForegroundWindow(), out uint fgPid);
            string held = string.Join("+", Modifiers.Where(k => IsDown(k)).Select(k => k.ToString("X2")));
            return (null, $"no-copy[owner={ProcessName(ownerPid)},fg={ProcessName(fgPid)}{(held.Length > 0 ? ",held=" + held : "")}]");
        }

        public void Dispose() => RestoreClipboard(_saved, _hadData);
    }

    private static WinForms.DataObject? SaveClipboard(out bool hadData)
    {
        bool any = false;
        var saved = Retry(() =>
        {
            var src = WinForms.Clipboard.GetDataObject();
            if (src == null) return null;
            var copy = new WinForms.DataObject();
            foreach (var f in src.GetFormats(false))
            {
                any = true;
                try { var d = src.GetData(f, false); if (d != null) copy.SetData(f, false, d); }
                catch { /* some formats (e.g. delayed-render) cannot be read back */ }
            }
            return copy;
        });
        hadData = any;
        return saved;
    }

    private static void RestoreClipboard(WinForms.DataObject? saved, bool hadData)
    {
        Retry<object?>(() =>
        {
            if (!hadData || saved == null || saved.GetFormats().Length == 0) WinForms.Clipboard.Clear();
            else
            {
                // Don't add the restored copy to Win+V clipboard history / cloud clipboard again.
                saved.SetData("ExcludeClipboardContentFromMonitorProcessing", false, new MemoryStream(new byte[4]));
                WinForms.Clipboard.SetDataObject(saved, true);
            }
            return null;
        });
    }

    private static T? Retry<T>(Func<T?> f)
    {
        for (int i = 0; i < 6; i++)
        {
            try { return f(); }
            catch (ExternalException) { Thread.Sleep(40); } // clipboard locked by another app
        }
        return default;
    }

    // ---------------------------------------------------------------- keyboard

    private const ushort VK_SHIFT = 0x10, VK_CONTROL = 0x11, VK_MENU = 0x12, VK_LWIN = 0x5B, VK_RWIN = 0x5C, VK_INSERT = 0x2D;
    private static readonly ushort[] Modifiers = { VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5 };

    private static bool IsDown(int vk) => (GetAsyncKeyState(vk) & 0x8000) != 0;

    /// <summary>
    /// Waits for the user to let go of the hotkey's modifiers; if they're still held after the
    /// timeout, sends key-ups for them so the simulated Ctrl+C isn't seen as Ctrl+Alt+C.
    /// </summary>
    public static bool ReleaseModifiers(TimeSpan timeout, ushort hotkeyVk = 0, bool maskAlt = true)
    {
        // Also wait for the hotkey's own key (e.g. R): Ctrl+C sent while it's still down can be
        // seen as Ctrl+R+C and ignored.
        var watch = hotkeyVk != 0 ? Modifiers.Append(hotkeyVk).ToArray() : Modifiers;
        var sw = Stopwatch.StartNew();
        while (sw.Elapsed < timeout && watch.Any(k => IsDown(k))) Thread.Sleep(10);
        var held = watch.Where(k => IsDown(k)).ToList();
        if (held.Count == 0) return true;
        if (maskAlt && held.Any(k => k is VK_MENU or 0xA4 or 0xA5 or VK_LWIN or VK_RWIN))
            SendInput(2, new[] { KeyVk(0xE8, false), KeyVk(0xE8, true) }, Marshal.SizeOf<INPUT>());
        foreach (var k in held) { SendInput(1, new[] { KeyScan(k, true) }, Marshal.SizeOf<INPUT>()); Thread.Sleep(10); }
        return false;
    }

    /// <summary>Modifier+key using scan codes, paced one event at a time: low-level keyboard hooks
    /// (dictation tools, key remappers) can otherwise reorder a burst.</summary>
    public static uint SendChordScan(ushort modifier, ushort key)
    {
        var inputs = modifier == 0
            ? new[] { KeyScan(key, false), KeyScan(key, true) }
            : new[] { KeyScan(modifier, false), KeyScan(key, false), KeyScan(key, true), KeyScan(modifier, true) };
        uint sent = 0;
        foreach (var i in inputs)
        {
            sent += SendInput(1, new[] { i }, Marshal.SizeOf<INPUT>());
            Thread.Sleep(15);
        }
        return sent;
    }

    public static uint SendCtrlC() => SendChordScan(VK_CONTROL, 0x43);
    public static uint SendChord(ushort modifier, ushort key) => SendChordScan(modifier, key);

    public static uint SendText(string text)
    {
        uint sent = 0;
        foreach (char c in text)
        {
            sent += SendInput(2, new[] { Unicode(c, false), Unicode(c, true) }, Marshal.SizeOf<INPUT>());
            Thread.Sleep(8);
        }
        return sent;
    }

    private static readonly HashSet<ushort> ExtendedKeys = new()
    {
        0x2D, 0x2E, 0x24, 0x23, 0x21, 0x22, 0x25, 0x26, 0x27, 0x28, // Ins Del Home End PgUp PgDn arrows
        0xA3, 0xA5, 0x5B, 0x5C, 0x6F, 0x90,                          // RCtrl RAlt Win Divide NumLock
    };

    private static INPUT KeyScan(ushort vk, bool up)
    {
        ushort scan = (ushort)MapVirtualKey(vk, 0 /* MAPVK_VK_TO_VSC */);
        uint flags = 0x0008u /* SCANCODE */ | (up ? 0x0002u : 0) | (ExtendedKeys.Contains(vk) ? 0x0001u : 0);
        if (scan == 0) return KeyVk(vk, up);
        return new INPUT { type = 1, U = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = flags } } };
    }

    private static INPUT KeyVk(ushort vk, bool up) => new()
    {
        type = 1,
        U = new InputUnion { ki = new KEYBDINPUT { wVk = vk, dwFlags = up ? 0x0002u : 0 } },
    };

    private static INPUT Unicode(char c, bool up) => new()
    {
        type = 1,
        U = new InputUnion { ki = new KEYBDINPUT { wScan = c, dwFlags = 0x0004u | (up ? 0x0002u : 0) } },
    };

    // ---------------------------------------------------------------- windows / processes

    public static string ForegroundDescription()
    {
        IntPtr h = GetForegroundWindow();
        GetWindowThreadProcessId(h, out uint pid);
        return $"{ProcessName(pid)}/{ClassOf(h)}";
    }

    private static string ClassOf(IntPtr h)
    {
        var cls = new System.Text.StringBuilder(256);
        GetClassName(h, cls, cls.Capacity);
        return cls.ToString();
    }

    private static string ProcessName(uint pid)
    {
        try { return Process.GetProcessById((int)pid).ProcessName; } catch { return "?"; }
    }

    private static IntPtr FocusWindow(uint tid)
    {
        var info = new GUITHREADINFO { cbSize = Marshal.SizeOf<GUITHREADINFO>() };
        return GetGUIThreadInfo(tid, ref info) ? info.hwndFocus : IntPtr.Zero;
    }

    /// <summary>
    /// True if the process runs at a higher integrity level than we do (e.g. an elevated admin
    /// window). Windows' UIPI then silently drops our simulated keys and UIA access.
    /// </summary>
    public static bool IsMoreElevatedThanUs(uint pid)
    {
        int ours = IntegrityLevel(Process.GetCurrentProcess().Handle);
        IntPtr h = OpenProcess(0x1000 /* QUERY_LIMITED_INFORMATION */, false, pid);
        if (h == IntPtr.Zero) return false; // can't tell; let the normal path try
        try
        {
            int theirs = IntegrityLevel(h);
            // -1: token not readable from our level, which itself means it's above us
            return theirs == -1 ? ours < 0x3000 : theirs > ours;
        }
        finally { CloseHandle(h); }
    }

    private static int IntegrityLevel(IntPtr process)
    {
        if (!OpenProcessToken(process, 0x0008 /* TOKEN_QUERY */, out IntPtr token)) return -1;
        try
        {
            GetTokenInformation(token, 25 /* TokenIntegrityLevel */, IntPtr.Zero, 0, out int len);
            IntPtr buf = Marshal.AllocHGlobal(len);
            try
            {
                if (!GetTokenInformation(token, 25, buf, len, out _)) return -1;
                IntPtr sid = Marshal.ReadIntPtr(buf); // TOKEN_MANDATORY_LABEL.Label.Sid
                int count = Marshal.ReadByte(GetSidSubAuthorityCount(sid));
                return Marshal.ReadInt32(GetSidSubAuthority(sid, (uint)(count - 1)));
            }
            finally { Marshal.FreeHGlobal(buf); }
        }
        finally { CloseHandle(token); }
    }

    // ---------------------------------------------------------------- interop

    private const int WM_COPY = 0x0301;
    private const uint SMTO_ABORTIFHUNG = 0x0002;

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint type; public InputUnion U; }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct GUITHREADINFO
    {
        public int cbSize; public uint flags;
        public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
        public RECT rcCaret;
    }

    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint tid, ref GUITHREADINFO info);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardOwner();
    [DllImport("user32.dll")] private static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("user32.dll")]
    private static extern IntPtr SendMessageTimeout(IntPtr h, int msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);
    [DllImport("kernel32.dll")] private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr token, int cls, IntPtr info, int len, out int retLen);
    [DllImport("advapi32.dll")] private static extern IntPtr GetSidSubAuthorityCount(IntPtr sid);
    [DllImport("advapi32.dll")] private static extern IntPtr GetSidSubAuthority(IntPtr sid, uint index);
}
