using System.Runtime.InteropServices;
using System.Text.Json;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

public sealed class Settings
{
    public string Hotkey { get; set; } = "Ctrl+Alt+R";
    /// <summary>"kokoro" (default) or "piper".</summary>
    public string Voice { get; set; } = "kokoro";

    public static string FilePath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "ReadAloud", "settings.json");

    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings();
        }
        catch { /* corrupt file: fall back to defaults */ }
        var s = new Settings();
        s.Save();
        return s;
    }

    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Json));
    }
}

/// <summary>Global hotkey via RegisterHotKey on a message-only window.</summary>
public sealed class GlobalHotkey : WinForms.NativeWindow, IDisposable
{
    private const int WM_HOTKEY = 0x0312;
    private const uint MOD_ALT = 1, MOD_CONTROL = 2, MOD_SHIFT = 4, MOD_WIN = 8, MOD_NOREPEAT = 0x4000;
    private readonly int _id = 0xB001;
    private bool _registered;
    public event Action? Pressed;

    public GlobalHotkey()
    {
        CreateHandle(new WinForms.CreateParams { Parent = new IntPtr(-3) /* HWND_MESSAGE */ });
    }

    /// <summary>Registers e.g. "Ctrl+Alt+R". Returns false if the combination is taken or invalid.</summary>
    public bool Register(string combo, out string error)
    {
        Unregister();
        if (!TryParse(combo, out uint mods, out uint vk)) { error = $"Can't parse hotkey '{combo}'"; return false; }
        _registered = RegisterHotKey(Handle, _id, mods | MOD_NOREPEAT, vk);
        error = _registered ? "" : $"{combo} is already in use by another app (error {Marshal.GetLastWin32Error()})";
        return _registered;
    }

    public void Unregister()
    {
        if (_registered) UnregisterHotKey(Handle, _id);
        _registered = false;
    }

    public static bool TryParse(string combo, out uint mods, out uint vk)
    {
        mods = 0; vk = 0;
        foreach (var raw in combo.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            switch (raw.ToLowerInvariant())
            {
                case "ctrl": case "control": mods |= MOD_CONTROL; break;
                case "alt": mods |= MOD_ALT; break;
                case "shift": mods |= MOD_SHIFT; break;
                case "win": case "windows": mods |= MOD_WIN; break;
                default:
                    if (vk != 0) return false;
                    if (!Enum.TryParse<WinForms.Keys>(raw, true, out var key)) return false;
                    vk = (uint)key;
                    break;
            }
        }
        return vk != 0;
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
