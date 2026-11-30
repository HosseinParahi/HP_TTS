using System.Runtime.InteropServices;
using ReadAloud;
using ReadAloud.Core;
using WinForms = System.Windows.Forms;

namespace ReadAloud.Tests;

public class HotkeyParseTests
{
    [Theory]
    [InlineData("Ctrl+Alt+R", "Ctrl+Alt+R")]
    [InlineData("alt+ctrl+r", "Ctrl+Alt+R")]
    [InlineData("Win+Shift+F9", "Shift+Win+F9")]
    [InlineData("Ctrl+Alt+5", "Ctrl+Alt+5")]
    [InlineData("Control+Space", "Ctrl+Space")]
    public void ParsesAndFormats(string input, string expected)
    {
        Assert.True(Hotkey.TryParse(input, out var hk));
        Assert.Equal(expected, hk.ToString());
        Assert.True(Hotkey.TryParse(hk.ToString(), out var again));
        Assert.Equal(hk, again);
    }

    [Theory]
    [InlineData("")]
    [InlineData("Ctrl+Alt")]
    [InlineData("Ctrl+R+T")]
    [InlineData("Ctrl+NotAKey")]
    public void RejectsInvalid(string input) => Assert.False(Hotkey.TryParse(input, out _));
}

public class ConflictTests
{
    private static Hotkey H(string s) { Assert.True(Hotkey.TryParse(s, out var h), s); return h; }
    private static readonly Func<Hotkey, bool> Free = _ => true;

    [Theory]
    [InlineData("R")]
    [InlineData("F5")]
    [InlineData("Space")]
    public void NoModifierIsBlocked(string combo)
    {
        var (canSave, list) = HotkeyConflicts.Evaluate(H(combo), null, null, Free);
        Assert.False(canSave);
        Assert.Contains(list, c => c.Severity == ConflictSeverity.Block && c.Message.Contains("no modifier"));
    }

    [Fact]
    public void ShiftOnlyIsBlocked()
    {
        var (canSave, _) = HotkeyConflicts.Evaluate(H("Shift+R"), null, null, Free);
        Assert.False(canSave);
    }

    [Theory]
    [InlineData("Ctrl+C", "copy")]
    [InlineData("Ctrl+V", "paste")]
    [InlineData("Ctrl+Z", "undo")]
    [InlineData("Ctrl+A", "select all")]
    [InlineData("Ctrl+S", "save")]
    [InlineData("Ctrl+B", "bold")]
    [InlineData("Ctrl+Shift+T", "reopen closed tab")]
    [InlineData("Ctrl+Shift+Escape", "Task Manager")]
    [InlineData("Alt+Tab", "switch windows")]
    [InlineData("Alt+F4", "close window")]
    [InlineData("Win+E", "File Explorer")]
    [InlineData("Win+L", "lock PC")]
    [InlineData("Win+V", "clipboard history")]
    [InlineData("Win+3", "taskbar app")]
    public void KnownShortcutsWarnButAllowSave(string combo, string reasonFragment)
    {
        var (canSave, list) = HotkeyConflicts.Evaluate(H(combo), null, null, Free);
        Assert.True(canSave);
        Assert.Contains(list, c => c.Severity == ConflictSeverity.Warning && c.Message.Contains(reasonFragment));
    }

    [Theory]
    [InlineData("Ctrl+Alt+R")]
    [InlineData("Ctrl+Alt+Shift+S")]
    [InlineData("Ctrl+Shift+F12")]
    public void UncommonCombosAreFree(string combo)
    {
        var (canSave, list) = HotkeyConflicts.Evaluate(H(combo), null, null, Free);
        Assert.True(canSave);
        Assert.Single(list);
        Assert.Equal(ConflictSeverity.Info, list[0].Severity);
    }

    [Fact]
    public void TakenByAnotherAppIsBlocked()
    {
        var (canSave, list) = HotkeyConflicts.Evaluate(H("Ctrl+Alt+R"), null, null, _ => false);
        Assert.False(canSave);
        Assert.Contains(list, c => c.Severity == ConflictSeverity.Block && c.Message.Contains("already taken"));
    }

    [Fact]
    public void CurrentHotkeySkipsLiveTest()
    {
        // we own it, so RegisterHotKey would fail, but that's not a conflict
        bool probed = false;
        var (canSave, _) = HotkeyConflicts.Evaluate(H("Ctrl+Alt+R"), H("Ctrl+Alt+R"), null, _ => { probed = true; return false; });
        Assert.True(canSave);
        Assert.False(probed);
    }

    [Fact]
    public void BlockedByNoModifierDoesNotProbe()
    {
        bool probed = false;
        HotkeyConflicts.Evaluate(H("R"), null, null, _ => { probed = true; return true; });
        Assert.False(probed);
    }
}

public class PowerToysTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "ra_pt_" + Guid.NewGuid().ToString("N"));

    public PowerToysTests()
    {
        Directory.CreateDirectory(_dir);
        File.WriteAllText(Path.Combine(_dir, "settings.json"),
            """{"properties":{"activeConfiguration":{"value":"work"},"EditorShortcut":{"win":true,"ctrl":false,"alt":false,"shift":true,"code":81,"key":""}},"name":"Keyboard Manager","version":"1"}""");
        // Same shape as a real PowerToys default.json: Win+Shift+Enter runs Chrome, Ctrl+Alt+J remapped
        // in Word only, CapsLock remapped to Ctrl.
        File.WriteAllText(Path.Combine(_dir, "work.json"),
            """
            {"remapKeys":{"inProcess":[{"originalKeys":"20","newRemapKeys":"162"}]},
             "remapKeysToText":{"inProcess":[]},
             "remapShortcuts":{"global":[{"originalKeys":"91;160;13","exactMatch":false,"operationType":1,"runProgramFilePath":"chrome.exe"}],
                               "appSpecific":[{"originalKeys":"162;164;74","newRemapKeys":"17;67","targetApp":"winword.exe"}]},
             "remapShortcutsToText":{"global":[],"appSpecific":[]}}
            """);
    }

    public void Dispose() => Directory.Delete(_dir, true);

    private static Hotkey H(string s) { Assert.True(Hotkey.TryParse(s, out var h)); return h; }

    [Fact]
    public void ReadsActiveProfileShortcuts()
    {
        var remaps = PowerToysRemap.Load(_dir);
        Assert.Contains(remaps, r => r.Matches(H("Shift+Win+Enter")));
        Assert.Contains(remaps, r => r.Matches(H("Ctrl+Alt+J")) && r.Description.Contains("winword.exe"));
        Assert.Contains(remaps, r => r.Matches(H("Shift+Win+Q")) && r.Description.Contains("editor"));
    }

    [Fact]
    public void WarnsOnOverlapButAllowsSave()
    {
        var remaps = PowerToysRemap.Load(_dir);
        var (canSave, list) = HotkeyConflicts.Evaluate(H("Ctrl+Alt+J"), null, remaps, _ => true);
        Assert.True(canSave);
        Assert.Contains(list, c => c.Severity == ConflictSeverity.Warning && c.Message.StartsWith("PowerToys"));
    }

    [Fact]
    public void SingleKeyRemapOfAUsedKeyWarns()
    {
        var remaps = PowerToysRemap.Load(_dir);
        Assert.Contains(remaps, r => r.Matches(H("Ctrl+Alt+CapsLock")));
        Assert.DoesNotContain(remaps, r => r.Matches(H("Ctrl+Alt+R")));
    }

    [Fact]
    public void MissingOrBrokenConfigGivesNoRemaps()
    {
        Assert.Empty(PowerToysRemap.Load(Path.Combine(_dir, "does-not-exist")));
        File.WriteAllText(Path.Combine(_dir, "work.json"), "{ not json");
        var remaps = PowerToysRemap.Load(_dir);
        Assert.DoesNotContain(remaps, r => r.Matches(H("Shift+Win+Enter")));
    }

    [Fact]
    public void ThisMachinesConfigLoads()
    {
        var remaps = PowerToysRemap.Load(); // real %LOCALAPPDATA% config if PowerToys is installed
        Assert.NotNull(remaps);
    }
}

/// <summary>Live RegisterHotKey tests. Uses rare combinations so they don't collide with real apps.</summary>
[Collection("hotkeys")]
public class HotkeySwapTests
{
    private static readonly Hotkey A = new(Mods.Ctrl | Mods.Alt | Mods.Shift, WinForms.Keys.F9);
    private static readonly Hotkey B = new(Mods.Ctrl | Mods.Alt | Mods.Shift, WinForms.Keys.F10);
    private static readonly Hotkey C = new(Mods.Ctrl | Mods.Alt | Mods.Shift, WinForms.Keys.F11);

    [Fact]
    public void SwapRegistersNewThenReleasesOld()
    {
        Sta.Run(() =>
        {
            using var g = new GlobalHotkey();
            Assert.True(g.TrySwap(A, out _));
            Assert.False(GlobalHotkey.IsAvailable(A)); // we own A
            Assert.True(g.TrySwap(B, out var err), err);
            Assert.Equal(B, g.Current);
            Assert.True(GlobalHotkey.IsAvailable(A));  // A released
            Assert.False(GlobalHotkey.IsAvailable(B)); // B held
        });
        Assert.True(GlobalHotkey.IsAvailable(B)); // released on dispose
    }

    [Fact]
    public void FailedSwapKeepsOldHotkey()
    {
        // Another "app" (a separate thread with its own thread-level hotkey) holds C.
        using var holder = new HotkeyHolder(C);
        Sta.Run(() =>
        {
            using var g = new GlobalHotkey();
            Assert.True(g.TrySwap(A, out _));
            Assert.False(g.TrySwap(C, out var err));
            Assert.Contains("already taken", err);
            Assert.Equal(A, g.Current);
            Assert.False(GlobalHotkey.IsAvailable(A)); // A still registered and working
        });
    }

    [Fact]
    public void SuspendAndResume()
    {
        Sta.Run(() =>
        {
            using var g = new GlobalHotkey();
            Assert.True(g.TrySwap(A, out _));
            g.Suspend();
            Assert.True(GlobalHotkey.IsAvailable(A));
            Assert.True(g.Resume());
            Assert.False(GlobalHotkey.IsAvailable(A));
        });
    }

    [Fact]
    public void LiveEvaluateReportsTakenCombination()
    {
        using var holder = new HotkeyHolder(C);
        var (canSave, list) = HotkeyConflicts.Evaluate(C, A, null, GlobalHotkey.IsAvailable);
        Assert.False(canSave);
        Assert.Contains(list, c => c.Message.Contains("already taken"));
    }

    [Fact]
    public void SettingsFormShowsConflictsInline()
    {
        using var holder = new HotkeyHolder(C);
        Sta.Run(() =>
        {
            var s = new Settings { Hotkey = A.ToString() };
            using var form = new SettingsForm(s, null, new[] { "af_heart", "am_adam" }, false, new List<PowerToysRemap>());
            form.HotkeyInput.Record(new Hotkey(Mods.None, WinForms.Keys.R));
            Assert.False(form.CanSave);
            Assert.Contains("no modifier", form.HotkeyStatusText);

            form.HotkeyInput.Record(new Hotkey(Mods.Ctrl, WinForms.Keys.C));
            Assert.True(form.CanSave);
            Assert.Contains("copy", form.HotkeyStatusText);
            Assert.Contains("still save", form.HotkeyStatusText);

            form.HotkeyInput.Record(C);
            Assert.False(form.CanSave);
            Assert.Contains("already taken", form.HotkeyStatusText);

            form.HotkeyInput.Record(B);
            Assert.True(form.CanSave);
            Assert.Contains("is free", form.HotkeyStatusText);
        });
    }

    /// <summary>Holds a hotkey on its own thread (thread-level registration, hWnd = NULL).</summary>
    private sealed class HotkeyHolder : IDisposable
    {
        private readonly Thread _t;
        private readonly ManualResetEventSlim _ready = new(), _stop = new();
        public HotkeyHolder(Hotkey hk)
        {
            bool ok = false;
            _t = new Thread(() =>
            {
                ok = RegisterHotKey(IntPtr.Zero, 0x7777, (uint)hk.Mods | 0x4000, (uint)hk.Key);
                _ready.Set();
                _stop.Wait();
                UnregisterHotKey(IntPtr.Zero, 0x7777);
            });
            _t.Start();
            _ready.Wait();
            Assert.True(ok, "test setup: could not hold " + hk);
        }
        public void Dispose() { _stop.Set(); _t.Join(); }

        [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr h, int id, uint m, uint vk);
        [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr h, int id);
    }
}

public class StreamingSplitTests
{
    [Fact]
    public void LongFirstSentenceSplitsAtFirstClause()
    {
        var parts = TextSplitter.ForStreaming(
            "Reading aloud is one of the oldest ways people have shared stories, and it still works today. Second sentence here.");
        Assert.Equal(3, parts.Count);
        Assert.Equal("Reading aloud is one of the oldest ways people have shared stories,", parts[0]);
        Assert.Equal("and it still works today.", parts[1]);
        Assert.Equal("Second sentence here.", parts[2]);
    }

    [Fact]
    public void ShortFirstSentenceIsKept()
    {
        var parts = TextSplitter.ForStreaming("Hello, world. Another one, with a comma, that is long enough to matter here.");
        Assert.Equal(new[] { "Hello, world.", "Another one, with a comma, that is long enough to matter here." }, parts);
    }

    [Fact]
    public void NoClauseBreakKeepsSentence()
    {
        var text = "Reading aloud is one of the oldest ways people have shared stories and ideas.";
        Assert.Single(TextSplitter.ForStreaming(text));
    }

    [Fact]
    public void TinyTailIsNotSplitOff()
    {
        var text = "Reading aloud is one of the oldest ways people have shared stories and ideas, ok.";
        Assert.Single(TextSplitter.ForStreaming(text));
    }

    [Fact]
    public void AbbreviationsDoNotEndSentences()
    {
        var parts = TextSplitter.Sentences("Dr. Smith arrived at 10 a.m. today. He left.");
        Assert.Equal(new[] { "Dr. Smith arrived at 10 a.m. today.", "He left." }, parts);
    }

    [Theory]
    [InlineData("Done.", true)]
    [InlineData("Really?\"", true)]
    [InlineData("a clause,", false)]
    [InlineData("a clause;", false)]
    [InlineData("no punctuation", true)]
    public void EndsSentence(string s, bool expected) => Assert.Equal(expected, TextSplitter.EndsSentence(s));
}

public class SettingsAndStartupTests
{
    [Fact]
    public void SettingsRoundTrip()
    {
        string old = Settings.FilePath;
        Settings.FilePath = Path.Combine(Path.GetTempPath(), "ra_settings_" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            new Settings { Hotkey = "Ctrl+Shift+F12", Voice = "piper", KokoroVoice = "am_adam", Speed = 1.3f }.Save();
            var s = Settings.Load();
            Assert.Equal(("Ctrl+Shift+F12", "piper", "am_adam", 1.3f), (s.Hotkey, s.Voice, s.KokoroVoice, s.Speed));
            File.WriteAllText(Settings.FilePath, """{"Speed": 9}""");
            Assert.Equal(2.0f, Settings.Load().Speed); // clamped
        }
        finally { File.Delete(Settings.FilePath); Settings.FilePath = old; }
    }

    [Fact]
    public void StartupUsesHkcuRunKey()
    {
        string old = Startup.ValueName;
        Startup.ValueName = "ReadAloud_UnitTest_" + Guid.NewGuid().ToString("N")[..8];
        try
        {
            Assert.False(Startup.IsEnabled());
            Startup.Set(true, "\"C:\\fake\\ReadAloud.exe\"");
            Assert.True(Startup.IsEnabled());
            using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
                Assert.Equal("\"C:\\fake\\ReadAloud.exe\"", k!.GetValue(Startup.ValueName));
            Startup.Set(false);
            Assert.False(Startup.IsEnabled());
        }
        finally { Startup.Set(false); Startup.ValueName = old; }
    }
}

internal static class Sta
{
    public static void Run(Action a)
    {
        Exception? error = null;
        var t = new Thread(() => { try { a(); } catch (Exception e) { error = e; } });
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
        t.Join();
        if (error != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(error).Throw();
    }
}
