using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using ReadAloud.Core;
using WinForms = System.Windows.Forms;

namespace ReadAloud;

internal static class Program
{
    private const string SelfTestText =
        "Reading aloud is one of the oldest ways people have shared stories and ideas. " +
        "A good voice makes long articles easier to follow, especially when your eyes are tired. " +
        "Modern speech synthesis runs entirely on your own computer, so nothing you read is sent to the cloud.";

    [STAThread]
    private static int Main(string[] args)
    {
        bool showSettings = args.Length == 1 && args[0] == "--settings";
        if (args.Length > 0 && !showSettings)
        {
            AttachConsole(-1);
            try
            {
                return args[0] switch
                {
                    "--selftest" => SelfTest(args),
                    "--play-test" => PlayTest(args),
                    "--parity" => Parity(args),
                    "--capture-test" => CaptureTest(),
                    "--speak" => SpeakOnce(args),
                    "--write-icon" => WriteIcon(args),
                    _ => Usage(),
                };
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("FAIL: " + ex);
                return 2;
            }
        }

        using var mutex = new Mutex(true, @"Local\ReadAloud.TrayApp", out bool first);
        if (!first) return 0; // already running
        WinForms.Application.SetHighDpiMode(WinForms.HighDpiMode.PerMonitorV2);
        WinForms.Application.EnableVisualStyles();
        WinForms.Application.SetCompatibleTextRenderingDefault(false);
        var app = new TrayApp();
        if (showSettings) app.OpenSettingsOnStart();
        WinForms.Application.Run(app);
        return 0;
    }

    private static int WriteIcon(string[] args)
    {
        string path = args.Length > 1 ? args[1] : "ReadAloud.ico";
        TrayIcons.WriteIco(path);
        Console.WriteLine("wrote " + path);
        return 0;
    }

    private static int Usage()
    {
        Console.WriteLine("""
            ReadAloud                       run the tray app (hotkey from settings, default Ctrl+Alt+R)
            ReadAloud --settings            run the tray app and open the Settings window
            ReadAloud --selftest [--voice kokoro|piper] [--out file.wav] [--text "..."]
                                            synthesize a fixed text to WAV, report time to first audio
            ReadAloud --play-test [--voice kokoro|piper]   speak the self-test text through the speakers
            ReadAloud --speak "text" [--voice ...]         speak text and exit
            ReadAloud --parity [reference.json]            compare Kokoro tokens with Python kokoro-onnx (default shared/kokoro/kokoro_reference.json)
            ReadAloud --capture-test        open Notepad, type + select text, capture it via UIA and clipboard
            """);
        return 1;
    }

    private static string Arg(string[] args, string name, string def)
    {
        int i = Array.IndexOf(args, name);
        return i >= 0 && i + 1 < args.Length ? args[i + 1] : def;
    }

    private static int SelfTest(string[] args)
    {
        string voice = Arg(args, "--voice", "kokoro");
        string outPath = Arg(args, "--out", Path.Combine(Path.GetTempPath(), $"readaloud_selftest_{voice}.wav"));
        string text = Arg(args, "--text", SelfTestText);

        var sw = Stopwatch.StartNew();
        using var engine = ModelLocator.CreateEngine(voice);
        double load = sw.Elapsed.TotalSeconds;
        sw.Restart();
        engine.Synthesize("Ready.");
        double warm = sw.Elapsed.TotalSeconds;

        // Same pipeline as the app: sentences, first sentence = time to first audio.
        var sentences = args.Contains("--no-fast-start") ? TextSplitter.Sentences(text) : TextSplitter.ForStreaming(text);
        var all = new List<float>();
        double ttfa = 0;
        sw.Restart();
        foreach (var s in sentences)
        {
            all.AddRange(engine.Synthesize(s));
            if (ttfa == 0) ttfa = sw.Elapsed.TotalSeconds;
        }
        double total = sw.Elapsed.TotalSeconds;
        double audioSec = all.Count / (double)engine.SampleRate;
        AudioUtil.WriteWav(outPath, all.ToArray(), engine.SampleRate);

        float peak = all.Count == 0 ? 0 : all.Max(Math.Abs);
        bool ok = audioSec > 1 && peak > 0.01f && !all.Any(float.IsNaN) && ttfa < 2.0;
        Console.WriteLine($"engine={engine.Name} load={load:F2}s warmup={warm:F2}s sentences={sentences.Count} " +
                          $"ttfa={ttfa:F3}s total={total:F2}s audio={audioSec:F1}s rtf={total / audioSec:F3} peak={peak:F2} wav={outPath}");
        Console.WriteLine(ok ? "SELFTEST PASS" : "SELFTEST FAIL");
        return ok ? 0 : 1;
    }

    private static int PlayTest(string[] args)
    {
        string voice = Arg(args, "--voice", "kokoro");
        return SpeakAndWait(ModelLocator.CreateEngine(voice), SelfTestText) ? 0 : 1;
    }

    private static int SpeakOnce(string[] args)
    {
        string text = args.Length > 1 ? args[1] : SelfTestText;
        return SpeakAndWait(ModelLocator.CreateEngine(Arg(args, "--voice", "kokoro")), text) ? 0 : 1;
    }

    private static bool SpeakAndWait(ITtsEngine engine, string text)
    {
        engine.Synthesize("Ready.");
        using var speaker = new Speaker(engine);
        var done = new ManualResetEventSlim();
        Exception? error = null;
        speaker.Finished += () => done.Set();
        speaker.Failed += ex => { error = ex; done.Set(); };
        var sw = Stopwatch.StartNew();
        speaker.Speak(text);
        bool finished = done.Wait(TimeSpan.FromMinutes(3));
        Console.WriteLine($"engine={engine.Name} ttfa={speaker.LastTimeToFirstAudio:F3}s played={sw.Elapsed.TotalSeconds:F1}s " +
                          $"finished={finished} error={error?.Message ?? "none"}");
        bool ok = finished && error == null;
        Console.WriteLine(ok ? "PLAYTEST PASS" : "PLAYTEST FAIL");
        return ok;
    }

    /// <summary>shared/ file next to the exe's repo (walks up from the exe, like the models folder).</summary>
    private static string FindShared(string rel)
    {
        for (var d = new DirectoryInfo(AppContext.BaseDirectory); d != null; d = d.Parent)
        {
            var p = Path.Combine(d.FullName, "shared", rel);
            if (File.Exists(p)) return p;
        }
        return Path.Combine("shared", rel);
    }

    private static int Parity(string[] args)
    {
        string refPath = args.Length > 1 ? args[1] : FindShared("kokoro/kokoro_reference.json");
        var models = ModelLocator.FindModelsDir();
        using var k = new KokoroEngine(Path.Combine(models, ModelLocator.KokoroModel),
            Path.Combine(models, ModelLocator.KokoroVoices), Path.Combine(models, ModelLocator.EspeakDir));
        using var doc = JsonDocument.Parse(File.ReadAllText(refPath));
        int pass = 0, n = 0;
        foreach (var item in doc.RootElement.EnumerateArray())
        {
            n++;
            string text = item.GetProperty("text").GetString()!;
            string expPh = item.GetProperty("phonemes").GetString()!;
            var expTok = item.GetProperty("tokens").EnumerateArray().Select(e => e.GetInt32()).ToList();
            string ph = k.Phonemize(text);
            var tok = k.Tokenize(ph);
            bool same = tok.SequenceEqual(expTok);
            if (same) pass++;
            else
            {
                Console.OutputEncoding = System.Text.Encoding.UTF8;
                Console.WriteLine($"MISMATCH: {text}\n  python: {expPh}\n  csharp: {ph}");
            }
        }
        Console.WriteLine($"parity {pass}/{n} sentences token-identical");
        Console.WriteLine(pass == n ? "PARITY PASS" : "PARITY FAIL");
        return pass == n ? 0 : 1;
    }

    /// <summary>Opens Notepad, types text, selects all, and runs both capture paths.</summary>
    private static int CaptureTest()
    {
        const string expected = "ReadAloud capture test: the quick brown fox.";
        const string sentinel = "clipboard-sentinel-1234";
        // Keep the user's clipboard text to put back at the end.
        string? userClipboard = WinForms.Clipboard.ContainsText() ? WinForms.Clipboard.GetText() : null;
        WinForms.Clipboard.SetText(sentinel);

        var before = new HashSet<IntPtr>(TopWindows());
        Process.Start(new ProcessStartInfo("notepad.exe") { UseShellExecute = true });
        IntPtr hwnd = IntPtr.Zero;
        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (DateTime.UtcNow < deadline && hwnd == IntPtr.Zero)
        {
            Thread.Sleep(300);
            foreach (var w in TopWindows())
            {
                var cls = new System.Text.StringBuilder(256);
                GetClassName(w, cls, cls.Capacity);
                if (!before.Contains(w) && cls.ToString() == "Notepad") { hwnd = w; break; }
            }
        }
        if (hwnd == IntPtr.Zero) { Console.WriteLine("CAPTURETEST FAIL: no new Notepad window"); return 1; }
        Thread.Sleep(800);

        // Fill and select through UI Automation: no keystrokes needed for the setup.
        var doc = System.Windows.Automation.AutomationElement.FromHandle(hwnd).FindFirst(
            System.Windows.Automation.TreeScope.Descendants,
            new System.Windows.Automation.PropertyCondition(System.Windows.Automation.AutomationElement.ControlTypeProperty,
                System.Windows.Automation.ControlType.Document));
        ((System.Windows.Automation.ValuePattern)doc.GetCurrentPattern(System.Windows.Automation.ValuePattern.Pattern)).SetValue(expected);
        ((System.Windows.Automation.TextPattern)doc.GetCurrentPattern(System.Windows.Automation.TextPattern.Pattern)).DocumentRange.Select();
        Thread.Sleep(300);

        string? uia = null, clip = null, restored = null, combined = null;
        bool front = GetForegroundWindow() == hwnd;
        Console.WriteLine($"foreground={front}");
        if (front) // the clipboard paths send Ctrl+C: only ever to our own Notepad window
        {
            uia = SelectionCapture.TryUiAutomation(TimeSpan.FromSeconds(3));
            clip = SelectionCapture.TryClipboard();
            restored = WinForms.Clipboard.ContainsText() ? WinForms.Clipboard.GetText() : null;
            if (GetForegroundWindow() == hwnd) combined = SelectionCapture.Capture(true, true).text;
        }

        // Clean up through UIA (empty document, nothing to save), then close our window.
        ((System.Windows.Automation.ValuePattern)doc.GetCurrentPattern(System.Windows.Automation.ValuePattern.Pattern)).SetValue("");
        Thread.Sleep(300);
        PostMessage(hwnd, 0x0010 /* WM_CLOSE */, IntPtr.Zero, IntPtr.Zero);
        if (userClipboard != null) WinForms.Clipboard.SetText(userClipboard); else WinForms.Clipboard.Clear();

        static string Norm(string? s) => (s ?? "").Replace("\r", "").Trim();
        bool uiaOk = Norm(uia) == expected;
        bool clipOk = Norm(clip) == expected;
        bool restoreOk = restored == sentinel;
        bool combinedOk = Norm(combined) == expected;
        Console.WriteLine($"uia={(uiaOk ? "ok" : "FAIL")} [{Norm(uia)}]");
        if (!uiaOk && uia != null) Console.WriteLine("  uia codes: " + string.Join(" ", uia.Take(30).Select(ch => ((int)ch).ToString("x"))));
        Console.WriteLine($"clipboard={(clipOk ? "ok" : "FAIL")} [{Norm(clip)}]");
        Console.WriteLine($"clipboard restored={(restoreOk ? "ok" : "FAIL")} [{restored}]");
        Console.WriteLine($"capture()={(combinedOk ? "ok" : "FAIL")}");
        bool ok = uiaOk && clipOk && restoreOk && combinedOk;
        Console.WriteLine(ok ? "CAPTURETEST PASS" : "CAPTURETEST FAIL");
        return ok ? 0 : 1;
    }

    [DllImport("kernel32.dll")] private static extern bool AttachConsole(int pid);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    private delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr h);
    private static List<IntPtr> TopWindows()
    {
        var list = new List<IntPtr>();
        EnumWindows((h, _) => { if (IsWindowVisible(h)) list.Add(h); return true; }, IntPtr.Zero);
        return list;
    }
}



