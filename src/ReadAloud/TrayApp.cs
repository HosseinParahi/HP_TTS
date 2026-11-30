using ReadAloud.Core;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

public sealed class TrayApp : WinForms.ApplicationContext
{
    private readonly Settings _settings;
    private readonly WinForms.NotifyIcon _tray;
    private readonly GlobalHotkey _hotkey;
    private readonly WinForms.ToolStripMenuItem _kokoroItem, _piperItem, _stopItem;
    private readonly SynchronizationContext _ui;
    private Speaker? _speaker;
    private bool _busy;

    public TrayApp()
    {
        _ui = SynchronizationContext.Current ?? new WinForms.WindowsFormsSynchronizationContext();
        _settings = Settings.Load();

        _stopItem = new WinForms.ToolStripMenuItem("Stop", null, (_, _) => _speaker?.Stop()) { Enabled = false };
        _kokoroItem = new WinForms.ToolStripMenuItem("Kokoro (af_heart)", null, (_, _) => SwitchVoice("kokoro"));
        _piperItem = new WinForms.ToolStripMenuItem("Piper (lessac, fast)", null, (_, _) => SwitchVoice("piper"));
        var voiceMenu = new WinForms.ToolStripMenuItem("Voice", null, _kokoroItem, _piperItem);
        var menu = new WinForms.ContextMenuStrip();
        menu.Items.Add(_stopItem);
        menu.Items.Add(voiceMenu);
        menu.Items.Add(new WinForms.ToolStripSeparator());
        menu.Items.Add(new WinForms.ToolStripMenuItem("Exit", null, (_, _) => ExitThread()));

        _tray = new WinForms.NotifyIcon
        {
            Icon = System.Drawing.SystemIcons.Information,
            Text = "ReadAloud: loading voice…",
            ContextMenuStrip = menu,
            Visible = true,
        };

        _hotkey = new GlobalHotkey();
        _hotkey.Pressed += OnHotkey;
        bool registered = _hotkey.Register(_settings.Hotkey, out string err);
        Log(registered ? $"hotkey {_settings.Hotkey} registered" : $"hotkey failed: {err}");
        if (!registered)
            Balloon("Hotkey unavailable", $"{err}. Edit {Settings.FilePath} to choose another.", WinForms.ToolTipIcon.Warning);

        SwitchVoice(_settings.Voice, initial: true);
    }

    private void SwitchVoice(string voice, bool initial = false)
    {
        voice = voice.Equals("piper", StringComparison.OrdinalIgnoreCase) ? "piper" : "kokoro";
        _kokoroItem.Checked = voice == "kokoro";
        _piperItem.Checked = voice == "piper";
        _settings.Voice = voice;
        _settings.Save();
        _tray.Text = "ReadAloud: loading voice…";
        Task.Run(() =>
        {
            try
            {
                var engine = ModelLocator.CreateEngine(voice);
                engine.Synthesize("Ready."); // warm up the session so the first hotkey press is fast
                _ui.Post(_ =>
                {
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
                            Balloon("Speech failed", ex.Message, WinForms.ToolTipIcon.Error);
                        }, null);
                    }
                    else _speaker.SetEngine(engine);
                    _tray.Text = $"ReadAloud: {engine.Name} – {_settings.Hotkey}";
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
        _hotkey.Dispose();
        _speaker?.Dispose();
        _tray.Visible = false;
        _tray.Dispose();
        base.ExitThreadCore();
    }
}

