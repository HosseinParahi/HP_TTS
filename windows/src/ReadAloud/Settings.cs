using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

public sealed class Settings
{
    public string Hotkey { get; set; } = "Ctrl+Alt+R";
    /// <summary>"kokoro" (default) or "piper".</summary>
    public string Voice { get; set; } = "kokoro";
    /// <summary>Kokoro voice id from voices-v1.0.bin, e.g. af_heart.</summary>
    public string KokoroVoice { get; set; } = "af_heart";
    /// <summary>Speech rate, 0.5 to 2.0.</summary>
    public float Speed { get; set; } = 1.0f;

    /// <summary>Overridable for tests.</summary>
    public static string FilePath { get; set; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "ReadAloud", "settings.json");

    private static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping, // keep "Ctrl+Alt+R" readable
    };

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath))
            {
                var s = JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings();
                s.Speed = Math.Clamp(s.Speed, 0.5f, 2.0f);
                return s;
            }
        }
        catch { /* corrupt file: fall back to defaults */ }
        var d = new Settings();
        d.Save();
        return d;
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Json));
    }

    public Settings Clone() => (Settings)MemberwiseClone();
}

/// <summary>Start with Windows via HKCU\...\Run (no admin needed).</summary>
public static class Startup
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public static string ValueName { get; set; } = "ReadAloud"; // overridable for tests

    public static string Command => $"\"{Environment.ProcessPath}\"";

    public static bool IsEnabled()
    {
        using var k = Registry.CurrentUser.OpenSubKey(RunKey);
        return k?.GetValue(ValueName) is string v && v.Length > 0;
    }

    public static void Set(bool enabled, string? command = null)
    {
        using var k = Registry.CurrentUser.CreateSubKey(RunKey);
        if (enabled) k.SetValue(ValueName, command ?? Command);
        else if (k.GetValue(ValueName) != null) k.DeleteValue(ValueName);
    }
}

/// <summary>Global hotkey via RegisterHotKey on a message-only window.</summary>
public sealed class GlobalHotkey : WinForms.NativeWindow, IDisposable
{
    private const int WM_HOTKEY = 0x0312;
    private const uint MOD_NOREPEAT = 0x4000;
    private int _id = 0xB001;
    private int _nextId = 0xB002;
    public Hotkey? Current { get; private set; }
    public event Action? Pressed;

    public GlobalHotkey()
    {
        CreateHandle(new WinForms.CreateParams { Parent = new IntPtr(-3) /* HWND_MESSAGE */ });
    }

    /// <summary>Registers e.g. "Ctrl+Alt+R". Returns false if the combination is taken or invalid.</summary>
    public bool Register(string combo, out string error)
    {
        if (!ReadAloud.Hotkey.TryParse(combo, out var hk)) { error = $"Can't parse hotkey '{combo}'"; return false; }
        return TrySwap(hk, out error);
    }

    /// <summary>
    /// Registers <paramref name="hk"/> before releasing the current hotkey, so a failure (combination
    /// taken by another app) leaves the old hotkey working.
    /// </summary>
    public bool TrySwap(Hotkey hk, out string error)
    {
        error = "";
        if (Current == hk) return true;
        int newId = _nextId++;
        if (!RegisterHotKey(Handle, newId, (uint)hk.Mods | MOD_NOREPEAT, (uint)hk.Key))
        {
            int err = Marshal.GetLastWin32Error();
            error = err == 1409 // ERROR_HOTKEY_ALREADY_REGISTERED
                ? $"{hk} is already taken by another app."
                : $"Windows refused {hk} (error {err}).";
            return false;
        }
        if (Current != null) UnregisterHotKey(Handle, _id);
        _id = newId;
        Current = hk;
        return true;
    }

    /// <summary>Live test: can this combination be registered right now? (registers and releases it)</summary>
    public static bool IsAvailable(Hotkey hk)
    {
        const int probeId = 0xBEEF;
        if (!RegisterHotKey(IntPtr.Zero, probeId, (uint)hk.Mods | MOD_NOREPEAT, (uint)hk.Key)) return false;
        UnregisterHotKey(IntPtr.Zero, probeId);
        return true;
    }

    /// <summary>Temporarily release the hotkey (e.g. while recording a new one).</summary>
    public void Suspend()
    {
        if (Current != null) UnregisterHotKey(Handle, _id);
    }

    public bool Resume()
    {
        if (Current is not { } hk) return true;
        return RegisterHotKey(Handle, _id, (uint)hk.Mods | MOD_NOREPEAT, (uint)hk.Key);
    }

    public void Unregister()
    {
        if (Current != null) UnregisterHotKey(Handle, _id);
        Current = null;
    }

    protected override void WndProc(ref WinForms.Message m)
    {
        if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == _id) Pressed?.Invoke();
        base.WndProc(ref m);
    }

    public void Dispose()
    {
        Unregister();
        DestroyHandle();
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);
}
