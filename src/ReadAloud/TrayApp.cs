using ReadAloud.Core;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

public sealed class TrayApp : WinForms.ApplicationContext
{
    private Settings _settings;
    private readonly WinForms.NotifyIcon _tray;
    private readonly GlobalHotkey _hotkey;
    private readonly WinForms.ToolStripMenuItem _kokoroItem, _piperItem, _stopItem;
    private readonly SynchronizationContext _ui;
    private Speaker? _speaker;
    private SettingsForm? _settingsForm;
    private bool _busy;
    private int _loadGeneration;

    public TrayApp()
    {
        _ui = SynchronizationContext.Current ?? new WinForms.WindowsFormsSynchronizationContext();
        _settings = Settings.Load();

        _stopItem = new WinForms.ToolStripMenuItem("Stop", null, (_, _) => _speaker?.Stop()) { Enabled = false };
        _kokoroItem = new WinForms.ToolStripMenuItem("Kokoro", null, (_, _) => ApplyVoice("kokoro", _settings.KokoroVoice, _settings.Speed));
        _piperItem = new WinForms.ToolStripMenuItem("Piper (fast)", null, (_, _) => ApplyVoice("piper", _settings.KokoroVoice, _settings.Speed));
        var voiceMenu = new WinForms.ToolStripMenuItem("Voice", null, _kokoroItem, _piperItem);
        var menu = new WinForms.ContextMenuStrip();
        menu.Items.Add(_stopItem);
        menu.Items.Add(voiceMenu);
        menu.Items.Add(new WinForms.ToolStripMenuItem("Settings…", null, (_, _) => ShowSettings()));
        menu.Items.Add(new WinForms.ToolStripSeparator());
        menu.Items.Add(new WinForms.ToolStripMenuItem("Exit", null, (_, _) => ExitThread()));

        _tray = new WinForms.NotifyIcon
        {
            Icon = System.Drawing.SystemIcons.Information,
            Text = "ReadAloud: loading voice…",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _tray.DoubleClick += (_, _) => ShowSettings();

        _hotkey = new GlobalHotkey();
        _hotkey.Pressed += OnHotkey;
        bool registered = _hotkey.Register(_settings.Hotkey, out string err);
        Log(registered ? $"hotkey {_settings.Hotkey} registered" : $"hotkey failed: {err}");
        if (!registered)
            Balloon("Hotkey unavailable", $"{err} Open Settings… from the tray menu to choose another.", WinForms.ToolTipIcon.Warning);

        ApplyVoice(_settings.Voice, _settings.KokoroVoice, _settings.Speed, initial: true);
    }

    public void OpenSettingsOnStart() =>
        WinForms.Application.Idle += OpenOnce;

    private void OpenOnce(object? sender, EventArgs e)
    {
        WinForms.Application.Idle -= OpenOnce;
        ShowSettings();
    }

    private void ShowSettings()
    {
        if (_settingsForm is { IsDisposed: false }) { _settingsForm.Activate(); return; }
        List<string> voices;
        try { voices = Npz.ListNames(Path.Combine(ModelLocator.FindModelsDir(), ModelLocator.KokoroVoices)); }
        catch { voices = new() { _settings.KokoroVoice }; }

        _settingsForm = new SettingsForm(_settings, _hotkey.Current, voices, Startup.IsEnabled())
        {
            RecordingChanged = recording =>
            {
                // don't let the live hotkey fire (and get swallowed) while the user records a new one
                if (recording) _hotkey.Suspend(); else _hotkey.Resume();
            },
            Apply = ApplySettings,
        };
        _settingsForm.Show();
        _settingsForm.Activate();
    }

    /// <summary>Applies edited settings immediately. Returns an error message, or null on success.</summary>
    private string? ApplySettings(Settings s, bool startWithWindows)
    {
        if (!Hotkey.TryParse(s.Hotkey, out var hk)) return $"Can't parse hotkey '{s.Hotkey}'.";
        _hotkey.Resume(); // make sure the old hotkey is live again, so a failed swap keeps it
        if (!_hotkey.TrySwap(hk, out string err))
        {
            Log($"hotkey swap to {hk} failed: {err}");
            return err;
        }
        Log($"hotkey {hk} registered");

        try { Startup.Set(startWithWindows); }
        catch (Exception ex) { Log("startup registration failed: " + ex.Message); }

        bool reload = s.Voice != _settings.Voice || _speaker == null;
        _settings = s;
        _settings.Save();
        if (reload) ApplyVoice(s.Voice, s.KokoroVoice, s.Speed);
        else if (_speaker != null)
        {
            var engine = _speaker.Engine;
            lock (engine)
            {
                engine.Speed = s.Speed;
                if (engine is KokoroEngine k && k.Voice != s.KokoroVoice) k.SetVoice(s.KokoroVoice);
            }
            UpdateTrayText();
        }
        Log($"settings applied: hotkey={s.Hotkey} voice={s.Voice}/{s.KokoroVoice} speed={s.Speed:0.00} startup={startWithWindows}");
        return null;
    }

    private void ApplyVoice(string voice, string kokoroVoice, float speed, bool initial = false)
    {
        voice = voice.Equals("piper", StringComparison.OrdinalIgnoreCase) ? "piper" : "kokoro";
        _kokoroItem.Checked = voice == "kokoro";
        _piperItem.Checked = voice == "piper";
        _settings.Voice = voice;
        _settings.Save();
        _tray.Text = "ReadAloud: loading voice…";
        int gen = ++_loadGeneration;
        Task.Run(() =>
        {
            try
            {
                var engine = ModelLocator.CreateEngine(voice, kokoroVoice: kokoroVoice, speed: speed);
                engine.Synthesize("Ready."); // warm up the session so the first hotkey press is fast
                _ui.Post(_ =>
                {
                    if (gen != _loadGeneration) { engine.Dispose(); return; } // a newer switch won
                    if (_speaker == null)
                    {
                        _speaker = new Speaker(engine);
                        _speaker.Started += () =>
                        {
                            Log($"audio started, time to first audio {_speaker.LastTimeToFirstAudio:F3}s");
                            _ui.Post(_ => _stopItem.Enabled = true, null);
                        };
                        _speaker.Finished += () => { Log("finished"); _ui.Post(_ => _stopItem.Enabled = false, null); };
                        _speaker.Failed += ex => _ui.Post(_ =>
                        {
                            _stopItem.Enabled = false;
                            Log("speech failed: " + ex);
                            Balloon("Speech failed", ex.Message, WinForms.ToolTipIcon.Error);
                        }, null);
                    }
                    else _speaker.SetEngine(engine);
                    UpdateTrayText();
                    Log($"voice ready: {engine.Name}");
                    if (!initial) Balloon("Voice changed", engine.Name, WinForms.ToolTipIcon.Info);
                }, null);
            }
            catch (Exception ex)
            {
                _ui.Post(_ =>
                {
                    _tray.Text = "ReadAloud: voice failed to load";
                    Log("voice load failed: " + ex);
                    Balloon("Couldn't load voice", ex.Message, WinForms.ToolTipIcon.Error);
                }, null);
            }
        });
    }

    private void UpdateTrayText()
    {
        string text = $"ReadAloud: {_speaker?.Engine.Name} – {_settings.Hotkey}";
        _tray.Text = text.Length > 127 ? text[..127] : text;
    }

    private void OnHotkey()
    {
        if (_speaker == null) { Balloon("Still loading", "The voice is still loading, try again in a moment.", WinForms.ToolTipIcon.Info); return; }
        if (_speaker.IsSpeaking) { _speaker.Stop(); _stopItem.Enabled = false; Log("hotkey: stopped"); return; }
        if (_busy) return;
        _busy = true;
        try
        {
            // UIA runs on its own MTA thread; the clipboard fallback runs here on the STA UI thread.
            var sw = System.Diagnostics.Stopwatch.StartNew();
            var (text, method) = SelectionCapture.Capture();
            Log($"hotkey: captured {text?.Length ?? 0} chars via {method} in {sw.ElapsedMilliseconds} ms");
            if (string.IsNullOrWhiteSpace(text))
            {
                Balloon("Nothing selected", "Select some text, then press " + _settings.Hotkey + ".", WinForms.ToolTipIcon.None);
                return;
            }
            _speaker.Speak(text);
        }
        finally { _busy = false; }
    }

    public static string LogPath =>
        Path.Combine(Path.GetDirectoryName(Settings.FilePath)!, "readaloud.log");

    public static void Log(string msg)
    {
        try { File.AppendAllText(LogPath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {msg}{Environment.NewLine}"); }
        catch { /* logging must never break the app */ }
    }

    private void Balloon(string title, string text, WinForms.ToolTipIcon icon) =>
        _tray.ShowBalloonTip(4000, title, text, icon);

    protected override void ExitThreadCore()
    {
        _settingsForm?.Close();
        _hotkey.Dispose();
        _speaker?.Dispose();
        _tray.Visible = false;
        _tray.Dispose();
        base.ExitThreadCore();
    }
}
