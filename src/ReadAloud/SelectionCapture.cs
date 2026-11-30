using System.Runtime.InteropServices;
using System.Windows.Automation;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

/// <summary>
/// Gets the selected text in the foreground app: UI Automation TextPattern first,
/// then a clipboard round-trip (save clipboard, Ctrl+C, read, restore).
/// </summary>
public static class SelectionCapture
{
    public enum Method { None, UiAutomation, Clipboard }

    public static (string? text, Method method) Capture(bool allowUia = true, bool allowClipboard = true)
    {
        if (allowUia)
        {
            string? t = TryUiAutomation(TimeSpan.FromMilliseconds(1500));
            if (!string.IsNullOrWhiteSpace(t)) return (t, Method.UiAutomation);
        }
        if (allowClipboard)
        {
            string? t = TryClipboard();
            if (!string.IsNullOrWhiteSpace(t)) return (t, Method.Clipboard);
        }
        return (null, Method.None);
    }

    /// <summary>TextPattern selection of the focused element. Runs on an MTA thread with a timeout,
    /// because UIA calls into a hung app can block.</summary>
    public static string? TryUiAutomation(TimeSpan timeout)
    {
        string? result = null;
        var t = new Thread(() =>
        {
            try
            {
                var el = AutomationElement.FocusedElement;
                if (el == null) return;
                if (el.TryGetCurrentPattern(TextPattern.Pattern, out object p) && p is TextPattern tp)
                {
                    var ranges = tp.GetSelection();
                    var text = string.Concat(ranges.Select(r => r.GetText(-1)));
                    if (!string.IsNullOrEmpty(text)) result = text;
                }
            }
            catch { /* element vanished, pattern unsupported, etc. */ }
        }) { IsBackground = true };
        t.SetApartmentState(ApartmentState.MTA);
        t.Start();
        return t.Join(timeout) ? result : null;
    }

    /// <summary>Clipboard round-trip. Must run on an STA thread (the WinForms UI thread is fine).</summary>
    public static string? TryClipboard()
    {
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
        {
            string? r = null;
            var t = new Thread(() => r = TryClipboard());
            t.SetApartmentState(ApartmentState.STA);
            t.Start(); t.Join();
            return r;
        }

        WaitForModifiersReleased(TimeSpan.FromMilliseconds(1000));
        var saved = SaveClipboard();
        uint seq = GetClipboardSequenceNumber();
        SendCtrlC();

        string? text = null;
        var deadline = DateTime.UtcNow.AddMilliseconds(600);
        while (DateTime.UtcNow < deadline)
        {
            if (GetClipboardSequenceNumber() != seq)
            {
                Thread.Sleep(30); // let the source app finish writing all formats
                text = Retry(() => WinForms.Clipboard.ContainsText() ? WinForms.Clipboard.GetText() : null);
                break;
            }
            Thread.Sleep(15);
        }
        RestoreClipboard(saved);
        return text;
    }

    private static WinForms.DataObject? SaveClipboard()
    {
        return Retry(() =>
        {
            var src = WinForms.Clipboard.GetDataObject();
            if (src == null) return null;
            var copy = new WinForms.DataObject();
            foreach (var f in src.GetFormats(false))
            {
                try { var d = src.GetData(f, false); if (d != null) copy.SetData(f, false, d); }
                catch { /* some formats (e.g. delayed-render) cannot be read back */ }
            }
            return copy;
        });
    }

    private static void RestoreClipboard(WinForms.DataObject? saved)
    {
        Retry<object?>(() =>
        {
            if (saved == null || saved.GetFormats().Length == 0) WinForms.Clipboard.Clear();
            else WinForms.Clipboard.SetDataObject(saved, true);
            return null;
        });
    }

    private static T? Retry<T>(Func<T?> f)
    {
        for (int i = 0; i < 5; i++)
        {
            try { return f(); }
            catch (ExternalException) { Thread.Sleep(40); } // clipboard locked by another app
        }
        return default;
    }

    private static void WaitForModifiersReleased(TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        int[] keys = { 0x10, 0x11, 0x12, 0x5B, 0x5C }; // Shift, Ctrl, Alt, LWin, RWin
        while (DateTime.UtcNow < deadline && keys.Any(k => (GetAsyncKeyState(k) & 0x8000) != 0))
            Thread.Sleep(15);
    }

    public static uint SendCtrlC() => SendChord(0x11, 0x43);

    public static uint SendChord(ushort modifier, ushort key)
    {
        var inputs = modifier == 0
            ? new[] { Key(key, false), Key(key, true) }
            : new[] { Key(modifier, false), Key(key, false), Key(key, true), Key(modifier, true) };
        // Paced one event at a time: low-level keyboard hooks (dictation tools, key remappers)
        // can otherwise reorder a burst so the modifier is released before the key arrives.
        uint sent = 0;
        foreach (var i in inputs)
        {
            sent += SendInput(1, new[] { i }, Marshal.SizeOf<INPUT>());
            Thread.Sleep(15);
        }
        return sent;
    }

    public static uint SendText(string text)
    {
        // One character at a time: some editors (WinUI Notepad) drop bursts of injected input.
        uint sent = 0;
        foreach (char c in text)
        {
            sent += SendInput(2, new[] { Unicode(c, false), Unicode(c, true) }, Marshal.SizeOf<INPUT>());
            Thread.Sleep(8);
        }
        return sent;
    }

    private static INPUT Key(ushort vk, bool up) => new()
    {
        type = 1,
        U = new InputUnion { ki = new KEYBDINPUT { wVk = vk, dwFlags = up ? 0x0002u : 0 } },
    };

    private static INPUT Unicode(char c, bool up) => new()
    {
        type = 1,
        U = new InputUnion { ki = new KEYBDINPUT { wScan = c, dwFlags = 0x0004u | (up ? 0x0002u : 0) } },
    };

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

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
}



