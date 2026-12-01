using System.Drawing;
using System.Runtime.InteropServices;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

/// <summary>Text box that records a key combination when pressed (does not type).</summary>
public sealed class HotkeyBox : WinForms.TextBox
{
    public Hotkey? Value { get; private set; }
    public event Action? ValueChanged;

    public HotkeyBox()
    {
        ReadOnly = true;
        BackColor = SystemColors.Window;
        Cursor = WinForms.Cursors.Hand;
        ShortcutsEnabled = false;
    }

    public void SetValue(Hotkey? hk)
    {
        Value = hk;
        Text = hk?.ToString() ?? "";
    }

    /// <summary>Same as the user pressing <paramref name="hk"/> in the box (used by tests).</summary>
    public void Record(Hotkey? hk)
    {
        SetValue(hk);
        ValueChanged?.Invoke();
    }

    protected override bool ProcessCmdKey(ref WinForms.Message msg, WinForms.Keys keyData)
    {
        var key = keyData & WinForms.Keys.KeyCode;
        if (key == WinForms.Keys.Tab && (keyData & WinForms.Keys.Modifiers) == 0)
            return base.ProcessCmdKey(ref msg, keyData); // keep Tab for navigation
        if (key is WinForms.Keys.Back or WinForms.Keys.Delete && (keyData & WinForms.Keys.Modifiers) == 0)
        {
            SetValue(null);
            ValueChanged?.Invoke();
            return true;
        }

        Mods mods = Mods.None;
        if ((keyData & WinForms.Keys.Control) != 0) mods |= Mods.Ctrl;
        if ((keyData & WinForms.Keys.Alt) != 0) mods |= Mods.Alt;
        if ((keyData & WinForms.Keys.Shift) != 0) mods |= Mods.Shift;
        if ((GetKeyState(0x5B) & 0x8000) != 0 || (GetKeyState(0x5C) & 0x8000) != 0) mods |= Mods.Win;

        if (Hotkey.IsModifierKey(key))
        {
            // show the modifiers held so far, wait for the real key
            Text = new Hotkey(mods, WinForms.Keys.None).ToString().Replace("+None", "+…").Replace("None", "…");
            return true;
        }
        SetValue(new Hotkey(mods, key));
        ValueChanged?.Invoke();
        return true;
    }

    protected override void OnKeyUp(WinForms.KeyEventArgs e)
    {
        // modifiers released without a key: show the recorded value again
        if (Hotkey.IsModifierKey(e.KeyCode) && e.Modifiers == 0) Text = Value?.ToString() ?? "";
        base.OnKeyUp(e);
    }

    // While the box has focus, a low-level keyboard hook sees keys before RegisterHotKey dispatch.
    // Without it, a combination another app has registered can't be recorded at all (the other app
    // gets it), so the "already taken" check would never be shown.
    private IntPtr _hook;
    private LowLevelKeyboardProc? _proc;

    protected override void OnEnter(EventArgs e)
    {
        base.OnEnter(e);
        if (_hook == IntPtr.Zero)
        {
            _proc = HookProc;
            _hook = SetWindowsHookEx(13 /* WH_KEYBOARD_LL */, _proc, GetModuleHandle(null), 0);
        }
    }

    protected override void OnLeave(EventArgs e)
    {
        RemoveHook();
        base.OnLeave(e);
    }

    protected override void Dispose(bool disposing)
    {
        RemoveHook();
        base.Dispose(disposing);
    }

    private void RemoveHook()
    {
        if (_hook != IntPtr.Zero) UnhookWindowsHookEx(_hook);
        _hook = IntPtr.Zero;
    }

    private IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam)
    {
        const int WM_KEYDOWN = 0x100, WM_SYSKEYDOWN = 0x104;
        if (code >= 0 && Focused && (wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN))
        {
            var key = (WinForms.Keys)Marshal.ReadInt32(lParam); // KBDLLHOOKSTRUCT.vkCode
            if (!Hotkey.IsModifierKey(key))
            {
                Mods mods = Mods.None;
                if ((GetAsyncKeyState(0x11) & 0x8000) != 0) mods |= Mods.Ctrl;
                if ((GetAsyncKeyState(0x12) & 0x8000) != 0) mods |= Mods.Alt;
                if ((GetAsyncKeyState(0x10) & 0x8000) != 0) mods |= Mods.Shift;
                if ((GetAsyncKeyState(0x5B) & 0x8000) != 0 || (GetAsyncKeyState(0x5C) & 0x8000) != 0) mods |= Mods.Win;
                bool plainNav = mods == Mods.None && key is WinForms.Keys.Tab or WinForms.Keys.Escape or WinForms.Keys.Enter;
                if (!plainNav && mods != Mods.None)
                {
                    var hk = new Hotkey(mods, key);
                    BeginInvoke(() => Record(hk));
                    return (IntPtr)1; // swallow: don't trigger the other app's hotkey
                }
            }
        }
        return CallNextHookEx(_hook, code, wParam, lParam);
    }

    private delegate IntPtr LowLevelKeyboardProc(int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int id, LowLevelKeyboardProc fn, IntPtr mod, uint thread);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] private static extern short GetKeyState(int vk);
}

public sealed class SettingsForm : WinForms.Form
{
    private readonly Settings _settings;
    private readonly Hotkey? _current;
    private readonly List<PowerToysRemap> _remaps;
    private readonly HotkeyBox _hotkeyBox = new() { Width = 220 };
    private readonly WinForms.Label _hotkeyStatus = new() { AutoSize = false, Width = 420, Height = 60 };
    private readonly WinForms.RadioButton _kokoro = new() { Text = "Kokoro (natural)", AutoSize = true };
    private readonly WinForms.RadioButton _piper = new() { Text = "Piper (fast, low power)", AutoSize = true };
    private readonly WinForms.ComboBox _kokoroVoice = new() { DropDownStyle = WinForms.ComboBoxStyle.DropDownList, Width = 160 };
    private readonly WinForms.TrackBar _speed = new() { Minimum = 50, Maximum = 200, SmallChange = 5, LargeChange = 25, TickFrequency = 25, Width = 260 };
    private readonly WinForms.Label _speedLabel = new() { AutoSize = true };
    private readonly WinForms.CheckBox _startup = new() { Text = "Start ReadAloud when I sign in to Windows", AutoSize = true };
    private readonly WinForms.Button _save = new() { Text = "Save", AutoSize = true };
    private readonly WinForms.Button _cancel = new() { Text = "Cancel", AutoSize = true, DialogResult = WinForms.DialogResult.Cancel };
    private bool _canSave = true;

    /// <summary>Called on Save with the edited settings. Returns an error to show, or null on success.</summary>
    public Func<Settings, bool, string?>? Apply { get; set; }
    /// <summary>Called when the hotkey box gets/loses focus so the live hotkey doesn't fire while recording.</summary>
    public Action<bool>? RecordingChanged { get; set; }

    public SettingsForm(Settings settings, Hotkey? current, IReadOnlyList<string> kokoroVoices, bool startupEnabled,
                        List<PowerToysRemap>? remaps = null)
    {
        _settings = settings.Clone();
        _current = current;
        _remaps = remaps ?? PowerToysRemap.Load();

        Text = "ReadAloud settings";
        FormBorderStyle = WinForms.FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = WinForms.FormStartPosition.CenterScreen;
        AutoSize = true;
        AutoSizeMode = WinForms.AutoSizeMode.GrowAndShrink;
        Padding = new WinForms.Padding(12);
        AcceptButton = _save;
        CancelButton = _cancel;
        ShowInTaskbar = true;

        var layout = new WinForms.TableLayoutPanel { ColumnCount = 2, AutoSize = true, Dock = WinForms.DockStyle.Fill };
        layout.ColumnStyles.Add(new WinForms.ColumnStyle(WinForms.SizeType.AutoSize));
        layout.ColumnStyles.Add(new WinForms.ColumnStyle(WinForms.SizeType.AutoSize));

        WinForms.Label L(string t) => new() { Text = t, AutoSize = true, Anchor = WinForms.AnchorStyles.Left, Margin = new WinForms.Padding(0, 8, 12, 0) };

        // Hotkey
        var hk = new WinForms.FlowLayoutPanel { AutoSize = true, FlowDirection = WinForms.FlowDirection.TopDown, WrapContents = false };
        hk.Controls.Add(_hotkeyBox);
        hk.Controls.Add(new WinForms.Label { Text = "Click the box and press the new combination. Backspace clears it.", AutoSize = true, ForeColor = SystemColors.GrayText });
        hk.Controls.Add(_hotkeyStatus);
        layout.Controls.Add(L("Hotkey"), 0, 0);
        layout.Controls.Add(hk, 1, 0);

        // Voice
        var voice = new WinForms.FlowLayoutPanel { AutoSize = true, FlowDirection = WinForms.FlowDirection.TopDown, WrapContents = false };
        var kRow = new WinForms.FlowLayoutPanel { AutoSize = true, WrapContents = false };
        kRow.Controls.Add(_kokoro);
        kRow.Controls.Add(_kokoroVoice);
        voice.Controls.Add(kRow);
        voice.Controls.Add(_piper);
        layout.Controls.Add(L("Voice"), 0, 1);
        layout.Controls.Add(voice, 1, 1);

        // Speed
        var sp = new WinForms.FlowLayoutPanel { AutoSize = true, WrapContents = false };
        sp.Controls.Add(_speed);
        sp.Controls.Add(_speedLabel);
        layout.Controls.Add(L("Speed"), 0, 2);
        layout.Controls.Add(sp, 1, 2);

        layout.Controls.Add(new WinForms.Label { AutoSize = true }, 0, 3);
        layout.Controls.Add(_startup, 1, 3);

        var buttons = new WinForms.FlowLayoutPanel { AutoSize = true, FlowDirection = WinForms.FlowDirection.RightToLeft, Dock = WinForms.DockStyle.Fill };
        buttons.Controls.Add(_cancel);
        buttons.Controls.Add(_save);
        layout.Controls.Add(buttons, 0, 4);
        layout.SetColumnSpan(buttons, 2);
        Controls.Add(layout);

        // Values
        _hotkeyBox.SetValue(Hotkey.TryParse(_settings.Hotkey, out var h) ? h : null);
        _kokoroVoice.Items.AddRange(kokoroVoices.Cast<object>().ToArray());
        _kokoroVoice.SelectedItem = kokoroVoices.Contains(_settings.KokoroVoice) ? _settings.KokoroVoice : kokoroVoices.FirstOrDefault();
        (_settings.Voice == "piper" ? _piper : _kokoro).Checked = true;
        _speed.Value = (int)Math.Round(Math.Clamp(_settings.Speed, 0.5f, 2f) * 100);
        _startup.Checked = startupEnabled;
        UpdateSpeedLabel();
        UpdateVoiceEnabled();
        ValidateHotkey();

        _hotkeyBox.ValueChanged += ValidateHotkey;
        _hotkeyBox.Enter += (_, _) => RecordingChanged?.Invoke(true);
        _hotkeyBox.Leave += (_, _) => RecordingChanged?.Invoke(false);
        _speed.ValueChanged += (_, _) => UpdateSpeedLabel();
        _kokoro.CheckedChanged += (_, _) => UpdateVoiceEnabled();
        _save.Click += (_, _) => DoSave();
        FormClosed += (_, _) => RecordingChanged?.Invoke(false);
    }

    /// <summary>For tests: the status lines currently shown under the hotkey box.</summary>
    public string HotkeyStatusText => _hotkeyStatus.Text;
    public bool CanSave => _canSave;
    public HotkeyBox HotkeyInput => _hotkeyBox;

    private void UpdateSpeedLabel() => _speedLabel.Text = $"{_speed.Value / 100.0:0.00}×";
    private void UpdateVoiceEnabled() => _kokoroVoice.Enabled = _kokoro.Checked;

    private void ValidateHotkey()
    {
        if (_hotkeyBox.Value is not { } hk)
        {
            _canSave = false;
            _hotkeyStatus.ForeColor = Color.Firebrick;
            _hotkeyStatus.Text = "⛔ Press a key combination.";
            _save.Enabled = false;
            return;
        }
        var (canSave, conflicts) = HotkeyConflicts.Evaluate(hk, _current, _remaps, GlobalHotkey.IsAvailable);
        _canSave = canSave;
        _save.Enabled = canSave;
        bool warn = conflicts.Any(c => c.Severity == ConflictSeverity.Warning);
        _hotkeyStatus.ForeColor = !canSave ? Color.Firebrick : warn ? Color.DarkGoldenrod : Color.ForestGreen;
        _hotkeyStatus.Text = string.Join(Environment.NewLine, conflicts.Select(c => c.Severity switch
        {
            ConflictSeverity.Block => "⛔ " + c.Message,
            ConflictSeverity.Warning => "⚠ " + c.Message,
            _ => "✓ " + c.Message,
        }));
        if (canSave && warn) _hotkeyStatus.Text += Environment.NewLine + "You can still save it.";
    }

    private void DoSave()
    {
        if (!_canSave || _hotkeyBox.Value is not { } hk) return;
        var s = _settings.Clone();
        s.Hotkey = hk.ToString();
        s.Voice = _piper.Checked ? "piper" : "kokoro";
        s.KokoroVoice = _kokoroVoice.SelectedItem as string ?? s.KokoroVoice;
        s.Speed = _speed.Value / 100f;
        string? error = Apply?.Invoke(s, _startup.Checked);
        if (error != null)
        {
            _hotkeyStatus.ForeColor = Color.Firebrick;
            _hotkeyStatus.Text = "⛔ " + error;
            return;
        }
        DialogResult = WinForms.DialogResult.OK;
        Close();
    }
}
