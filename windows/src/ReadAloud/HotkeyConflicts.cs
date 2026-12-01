using System.Text.Json;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

[Flags]
public enum Mods : uint { None = 0, Alt = 1, Ctrl = 2, Shift = 4, Win = 8 }

/// <summary>A modifier set plus one non-modifier key, e.g. Ctrl+Alt+R.</summary>
public readonly record struct Hotkey(Mods Mods, WinForms.Keys Key)
{
    public static bool TryParse(string? text, out Hotkey hk)
    {
        hk = default;
        if (string.IsNullOrWhiteSpace(text)) return false;
        Mods mods = Mods.None;
        WinForms.Keys key = WinForms.Keys.None;
        foreach (var raw in text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            switch (raw.ToLowerInvariant())
            {
                case "ctrl": case "control": mods |= Mods.Ctrl; break;
                case "alt": mods |= Mods.Alt; break;
                case "shift": mods |= Mods.Shift; break;
                case "win": case "windows": mods |= Mods.Win; break;
                default:
                    if (key != WinForms.Keys.None) return false;
                    if (!TryParseKey(raw, out key)) return false;
                    break;
            }
        }
        if (key == WinForms.Keys.None) return false;
        hk = new Hotkey(mods, key);
        return true;
    }

    private static bool TryParseKey(string s, out WinForms.Keys key)
    {
        if (s.Length == 1 && char.IsDigit(s[0])) { key = WinForms.Keys.D0 + (s[0] - '0'); return true; }
        return Enum.TryParse(s, true, out key) && !IsModifierKey(key) && key != WinForms.Keys.None;
    }

    public static bool IsModifierKey(WinForms.Keys k) => k is
        WinForms.Keys.ControlKey or WinForms.Keys.LControlKey or WinForms.Keys.RControlKey or
        WinForms.Keys.ShiftKey or WinForms.Keys.LShiftKey or WinForms.Keys.RShiftKey or
        WinForms.Keys.Menu or WinForms.Keys.LMenu or WinForms.Keys.RMenu or
        WinForms.Keys.LWin or WinForms.Keys.RWin or WinForms.Keys.Control or WinForms.Keys.Shift or WinForms.Keys.Alt;

    public override string ToString()
    {
        var parts = new List<string>();
        if (Mods.HasFlag(Mods.Ctrl)) parts.Add("Ctrl");
        if (Mods.HasFlag(Mods.Alt)) parts.Add("Alt");
        if (Mods.HasFlag(Mods.Shift)) parts.Add("Shift");
        if (Mods.HasFlag(Mods.Win)) parts.Add("Win");
        parts.Add(KeyName(Key));
        return string.Join("+", parts);
    }

    public static string KeyName(WinForms.Keys k) => k switch
    {
        >= WinForms.Keys.D0 and <= WinForms.Keys.D9 => ((int)(k - WinForms.Keys.D0)).ToString(),
        WinForms.Keys.Oemcomma => "Oemcomma",
        _ => k.ToString(),
    };
}

public enum ConflictSeverity { Info, Warning, Block }

public sealed record Conflict(ConflictSeverity Severity, string Message);

/// <summary>
/// Static conflict checks for a candidate hotkey: no modifier (block), well-known Windows/app
/// shortcuts (warn), PowerToys Keyboard Manager remaps (warn). The live RegisterHotKey test is
/// done separately by <see cref="GlobalHotkey.TrySwap"/>.
/// </summary>
public static class HotkeyConflicts
{
    private static readonly (string combo, string reason)[] Known =
    {
        // Windows shell
        ("Alt+Tab", "Windows: switch windows"), ("Alt+F4", "Windows: close window"),
        ("Alt+Escape", "Windows: cycle windows"), ("Alt+Space", "Windows: window menu / PowerToys Run"),
        ("Ctrl+Alt+Delete", "Windows: security screen (reserved)"), ("Ctrl+Shift+Escape", "Windows: Task Manager"),
        ("Ctrl+Escape", "Windows: Start menu"), ("Ctrl+Alt+Tab", "Windows: persistent window switcher"),
        ("Shift+F10", "Windows: context menu"), ("Alt+Enter", "Windows/apps: properties / fullscreen"),
        ("Alt+PrintScreen", "Windows: screenshot of active window"), ("Ctrl+Alt+Up", "graphics driver: rotate screen"),
        ("Ctrl+Alt+Down", "graphics driver: rotate screen"), ("Ctrl+Alt+Left", "graphics driver: rotate screen"),
        ("Ctrl+Alt+Right", "graphics driver: rotate screen"),
        // Common editing (all apps)
        ("Ctrl+A", "select all"), ("Ctrl+C", "copy"), ("Ctrl+V", "paste"), ("Ctrl+X", "cut"),
        ("Ctrl+Z", "undo"), ("Ctrl+Y", "redo"), ("Ctrl+S", "save"), ("Ctrl+O", "open"), ("Ctrl+N", "new"),
        ("Ctrl+P", "print"), ("Ctrl+F", "find"), ("Ctrl+H", "replace / history"), ("Ctrl+B", "bold"),
        ("Ctrl+I", "italic"), ("Ctrl+U", "underline"), ("Ctrl+W", "close tab"), ("Ctrl+T", "new tab"),
        ("Ctrl+R", "reload (browsers)"), ("Ctrl+L", "address bar (browsers)"), ("Ctrl+D", "bookmark (browsers)"),
        ("Ctrl+E", "search / center text"), ("Ctrl+K", "insert link"), ("Ctrl+J", "downloads / justify"),
        ("Ctrl+G", "go to"), ("Ctrl+Tab", "next tab"), ("Ctrl+F4", "close document"),
        ("Ctrl+Enter", "send / page break"), ("Ctrl+Space", "IME / autocomplete"), ("Ctrl+Home", "start of document"),
        ("Ctrl+End", "end of document"),
        // Ctrl+Shift in Office and browsers
        ("Ctrl+Shift+T", "browsers: reopen closed tab"), ("Ctrl+Shift+N", "browsers: incognito window"),
        ("Ctrl+Shift+P", "browsers: private window; VS Code: command palette"), ("Ctrl+Shift+Delete", "browsers: clear browsing data"),
        ("Ctrl+Shift+I", "browsers: developer tools"), ("Ctrl+Shift+J", "browsers: console"),
        ("Ctrl+Shift+C", "browsers: inspect element; Office: copy format"), ("Ctrl+Shift+V", "paste as plain text"),
        ("Ctrl+Shift+B", "browsers: bookmarks bar"), ("Ctrl+Shift+O", "browsers: bookmark manager"),
        ("Ctrl+Shift+Tab", "previous tab"), ("Ctrl+Shift+L", "Office: bulleted list"), ("Ctrl+Shift+A", "Office: all caps"),
        ("Ctrl+Shift+F", "Office: font"), ("Ctrl+Shift+S", "save as / apply style"), ("Ctrl+Shift+M", "Teams: mute"),
        ("Ctrl+Shift+E", "Word: track changes"), ("Ctrl+Shift+K", "Office: small caps"), ("Ctrl+Shift+H", "Office: hidden text"),
        ("Ctrl+Shift+D", "Word: double underline"), ("Ctrl+Shift+W", "browsers: close window"),
        ("Ctrl+Shift+Escape", "Windows: Task Manager"), ("Ctrl+Alt+V", "Office: paste special"),
        ("Ctrl+Alt+M", "Word: insert comment"), ("Ctrl+Alt+1", "Office: heading 1"), ("Ctrl+Alt+2", "Office: heading 2"),
        ("Ctrl+Alt+3", "Office: heading 3"), ("Alt+Left", "browsers: back"), ("Alt+Right", "browsers: forward"),
        ("Alt+D", "browsers: address bar"), ("Alt+Home", "browsers: home page"),
        ("Shift+Delete", "cut / delete permanently"), ("Shift+Insert", "paste"), ("Ctrl+Insert", "copy"),
    };

    // Most Win+<key> combinations are owned by the shell; these are the documented ones.
    private static readonly Dictionary<WinForms.Keys, string> WinKeys = new()
    {
        [WinForms.Keys.A] = "Quick Settings", [WinForms.Keys.B] = "focus tray", [WinForms.Keys.C] = "Copilot",
        [WinForms.Keys.D] = "show desktop", [WinForms.Keys.E] = "File Explorer", [WinForms.Keys.F] = "Feedback Hub",
        [WinForms.Keys.G] = "Game Bar", [WinForms.Keys.H] = "voice typing", [WinForms.Keys.I] = "Settings",
        [WinForms.Keys.J] = "focus tip", [WinForms.Keys.K] = "Cast", [WinForms.Keys.L] = "lock PC",
        [WinForms.Keys.M] = "minimize all", [WinForms.Keys.N] = "notifications", [WinForms.Keys.O] = "orientation lock",
        [WinForms.Keys.P] = "project display", [WinForms.Keys.Q] = "search", [WinForms.Keys.R] = "Run dialog",
        [WinForms.Keys.S] = "search", [WinForms.Keys.T] = "taskbar apps", [WinForms.Keys.U] = "Accessibility settings",
        [WinForms.Keys.V] = "clipboard history", [WinForms.Keys.W] = "Widgets", [WinForms.Keys.X] = "Quick Link menu",
        [WinForms.Keys.Z] = "Snap layouts", [WinForms.Keys.Tab] = "Task View", [WinForms.Keys.Space] = "switch input language",
        [WinForms.Keys.PrintScreen] = "screenshot", [WinForms.Keys.Left] = "snap", [WinForms.Keys.Right] = "snap",
        [WinForms.Keys.Up] = "maximize", [WinForms.Keys.Down] = "minimize", [WinForms.Keys.OemPeriod] = "emoji panel",
        [WinForms.Keys.OemSemicolon] = "emoji panel", [WinForms.Keys.Home] = "minimize others",
        [WinForms.Keys.Oemplus] = "Magnifier", [WinForms.Keys.OemMinus] = "Magnifier", [WinForms.Keys.Escape] = "close Magnifier",
        [WinForms.Keys.Enter] = "Narrator (Ctrl+Win+Enter)", [WinForms.Keys.Pause] = "System properties",
    };

    private static readonly Dictionary<Hotkey, string> KnownMap = BuildKnown();

    private static Dictionary<Hotkey, string> BuildKnown()
    {
        var d = new Dictionary<Hotkey, string>();
        foreach (var (combo, reason) in Known)
            if (Hotkey.TryParse(combo, out var hk)) d.TryAdd(hk, reason);
            else throw new InvalidOperationException("bad built-in shortcut " + combo);
        return d;
    }

    /// <summary>
    /// Full check for the settings window: static checks plus the live availability test.
    /// <paramref name="isAvailable"/> tries RegisterHotKey (see <see cref="GlobalHotkey.IsAvailable"/>);
    /// it is skipped when <paramref name="hk"/> is the hotkey we already own.
    /// Saving is allowed unless a Block conflict is present.
    /// </summary>
    public static (bool canSave, IReadOnlyList<Conflict> conflicts) Evaluate(
        Hotkey hk, Hotkey? current, IEnumerable<PowerToysRemap>? remaps, Func<Hotkey, bool> isAvailable)
    {
        var list = Check(hk, remaps).ToList();
        if (list.All(c => c.Severity != ConflictSeverity.Block) && hk != current && !isAvailable(hk))
            list.Insert(0, new(ConflictSeverity.Block, $"{hk} is already taken by another app. Pick another combination."));
        bool canSave = list.All(c => c.Severity != ConflictSeverity.Block);
        if (canSave && list.Count == 0)
            list.Add(new(ConflictSeverity.Info, $"{hk} is free."));
        return (canSave, list);
    }

    public static IReadOnlyList<Conflict> Check(Hotkey hk, IEnumerable<PowerToysRemap>? remaps = null)
    {
        var list = new List<Conflict>();
        if (hk.Mods == Mods.None)
        {
            list.Add(new(ConflictSeverity.Block, $"{hk} has no modifier. Add Ctrl, Alt, Shift or Win, or the key stops working everywhere."));
            return list;
        }
        if (hk.Mods == Mods.Shift)
            list.Add(new(ConflictSeverity.Block, $"{hk} only uses Shift, which is needed for typing. Add Ctrl, Alt or Win."));

        if (hk.Mods.HasFlag(Mods.Win))
        {
            if (WinKeys.TryGetValue(hk.Key, out var what))
                list.Add(new(ConflictSeverity.Warning, $"{hk} is a Windows shortcut ({what}); Windows usually keeps it."));
            else if (hk.Key is >= WinForms.Keys.D0 and <= WinForms.Keys.D9)
                list.Add(new(ConflictSeverity.Warning, $"{hk} opens taskbar app #{(int)(hk.Key - WinForms.Keys.D0)}."));
        }
        if (KnownMap.TryGetValue(hk, out var reason))
            list.Add(new(ConflictSeverity.Warning, $"{hk} is a common shortcut ({reason})."));

        foreach (var r in remaps ?? Enumerable.Empty<PowerToysRemap>())
            if (r.Matches(hk))
                list.Add(new(ConflictSeverity.Warning, $"PowerToys Keyboard Manager: {r.Description}"));
        return list;
    }
}

/// <summary>A PowerToys Keyboard Manager remap or shortcut that may swallow our hotkey.</summary>
public sealed record PowerToysRemap(Mods Mods, int Vk, bool SingleKey, string Description)
{
    public bool Matches(Hotkey hk) =>
        SingleKey
            ? Vk == (int)hk.Key || VkIsModifierOf(Vk, hk.Mods)
            : Vk == (int)hk.Key && Mods == hk.Mods;

    private static bool VkIsModifierOf(int vk, Mods mods) => vk switch
    {
        16 or 160 or 161 => mods.HasFlag(Mods.Shift),
        17 or 162 or 163 => mods.HasFlag(Mods.Ctrl),
        18 or 164 or 165 => mods.HasFlag(Mods.Alt),
        91 or 92 => mods.HasFlag(Mods.Win),
        _ => false,
    };

    public static string DefaultDir =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "PowerToys", "Keyboard Manager");

    /// <summary>Reads the active Keyboard Manager profile. Returns an empty list if PowerToys isn't configured.</summary>
    public static List<PowerToysRemap> Load(string? dir = null)
    {
        dir ??= DefaultDir;
        var result = new List<PowerToysRemap>();
        try
        {
            string profile = "default";
            string settings = Path.Combine(dir, "settings.json");
            if (File.Exists(settings))
            {
                using var s = JsonDocument.Parse(File.ReadAllText(settings));
                var props = s.RootElement.GetProperty("properties");
                if (props.TryGetProperty("activeConfiguration", out var ac) && ac.TryGetProperty("value", out var v))
                    profile = v.GetString() ?? profile;
                if (props.TryGetProperty("EditorShortcut", out var es))
                    AddShortcutObject(result, es, "opens the Keyboard Manager editor");
            }
            string file = Path.Combine(dir, profile + ".json");
            if (!File.Exists(file)) return result;
            using var doc = JsonDocument.Parse(File.ReadAllText(file));
            var root = doc.RootElement;

            if (root.TryGetProperty("remapKeys", out var rk))
                foreach (var e in Entries(rk))
                    if (ParseKeys(e, out var mods, out int vk, out int count) && count == 1)
                        result.Add(new(Mods.None, vk, true, $"key {VkName(vk)} is remapped"));

            foreach (var section in new[] { "remapShortcuts", "remapShortcutsToText" })
                if (root.TryGetProperty(section, out var rs))
                    foreach (var e in Entries(rs))
                        if (ParseKeys(e, out var mods, out int vk, out _))
                        {
                            string app = e.TryGetProperty("targetApp", out var ta) ? ta.GetString() ?? "" : "";
                            string what = new Hotkey(mods, (WinForms.Keys)vk).ToString();
                            result.Add(new(mods, vk, false,
                                $"{what} is remapped{(app.Length > 0 ? " in " + app : "")}."));
                        }
        }
        catch { /* unreadable config: no warnings rather than a crash */ }
        return result;
    }

    private static IEnumerable<JsonElement> Entries(JsonElement section)
    {
        foreach (var group in section.EnumerateObject()) // inProcess / global / appSpecific
            if (group.Value.ValueKind == JsonValueKind.Array)
                foreach (var e in group.Value.EnumerateArray()) yield return e;
    }

    private static bool ParseKeys(JsonElement e, out Mods mods, out int vk, out int count)
    {
        mods = Mods.None; vk = 0; count = 0;
        if (!e.TryGetProperty("originalKeys", out var ok)) return false;
        var codes = (ok.ValueKind == JsonValueKind.Number ? ok.GetInt32().ToString() : ok.GetString() ?? "")
            .Split(';', StringSplitOptions.RemoveEmptyEntries).Select(int.Parse).ToList();
        count = codes.Count;
        foreach (int c in codes)
        {
            switch (c)
            {
                case 16 or 160 or 161: mods |= Mods.Shift; break;
                case 17 or 162 or 163: mods |= Mods.Ctrl; break;
                case 18 or 164 or 165: mods |= Mods.Alt; break;
                case 91 or 92: mods |= Mods.Win; break;
                default: vk = c; break;
            }
        }
        if (count == 1 && vk == 0) vk = codes[0]; // a single modifier key remapped
        return vk != 0;
    }

    private static void AddShortcutObject(List<PowerToysRemap> list, JsonElement es, string what)
    {
        Mods m = Mods.None;
        if (es.TryGetProperty("win", out var w) && w.GetBoolean()) m |= Mods.Win;
        if (es.TryGetProperty("ctrl", out var c) && c.GetBoolean()) m |= Mods.Ctrl;
        if (es.TryGetProperty("alt", out var a) && a.GetBoolean()) m |= Mods.Alt;
        if (es.TryGetProperty("shift", out var s) && s.GetBoolean()) m |= Mods.Shift;
        int code = es.TryGetProperty("code", out var k) ? k.GetInt32() : 0;
        if (code != 0) list.Add(new(m, code, false, $"{new Hotkey(m, (WinForms.Keys)code)} {what}."));
    }

    private static string VkName(int vk) => ((WinForms.Keys)vk).ToString();
}
