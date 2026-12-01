using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace ReadAloud.Core;

/// <summary>
/// espeak-ng text-to-IPA, ported from the Python `phonemizer` EspeakBackend
/// (preserve_punctuation=True, with_stress=True, strip=False) that kokoro-onnx uses.
/// espeak-ng keeps process-global state, so every call is serialized.
/// </summary>
public sealed class Espeak
{
    private static readonly object Gate = new();
    private static bool _initialized;
    private static string? _voice;

    // phonemizer's default marks; '.' and ',' only count when not between digits.
    private static readonly Regex MarksRe = new(
        @"(\s*(?:[;:!?¡¿—…""«»“”(){}\[\]]|(?<![0-9])[,.]|[,.](?![0-9]))+\s*)+",
        RegexOptions.Compiled);
    private static readonly Regex UnderscoresRe = new("_+", RegexOptions.Compiled);

    public Espeak(string espeakDir, string voice = "en-us")
    {
        lock (Gate)
        {
            if (!_initialized)
            {
                string dll = Path.Combine(espeakDir, "espeak-ng.dll");
                if (!File.Exists(dll)) throw new FileNotFoundException("espeak-ng.dll not found", dll);
                NativeLibrary.SetDllImportResolver(typeof(Espeak).Assembly, (name, asm, path) =>
                    name == "espeak-ng" ? NativeLibrary.Load(dll) : IntPtr.Zero);

                // espeak_Initialize wants the directory that *contains* espeak-ng-data.
                string dataParent = espeakDir;
                if (!Directory.Exists(Path.Combine(dataParent, "espeak-ng-data")))
                    throw new DirectoryNotFoundException($"espeak-ng-data not found under {espeakDir}");
                int sr = Native.espeak_Initialize(0x02 /* AUDIO_OUTPUT_SYNCHRONOUS */, 0, dataParent, 0);
                if (sr <= 0) throw new InvalidOperationException($"espeak_Initialize failed ({sr})");
                _initialized = true;
            }
            if (_voice != voice)
            {
                int rc = Native.espeak_SetVoiceByName(voice);
                if (rc != 0) throw new InvalidOperationException($"espeak_SetVoiceByName({voice}) failed ({rc})");
                _voice = voice;
            }
        }
    }

    /// <summary>Phonemize like phonemizer.phonemize(text, preserve_punctuation=True, with_stress=True).</summary>
    public string Phonemize(string text)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var outLines = new List<string>();
        lock (Gate)
        {
            foreach (var line in lines)
                outLines.Add(PhonemizeLine(line));
        }
        return string.Join("\n", outLines);
    }

    private static string PhonemizeLine(string line)
    {
        // Punctuation.preserve: chunks of text between marks, marks kept verbatim.
        var parts = new List<(bool isMark, string value)>();
        int cursor = 0;
        foreach (Match m in MarksRe.Matches(line))
        {
            if (m.Index > cursor) parts.Add((false, line[cursor..m.Index]));
            parts.Add((true, m.Value));
            cursor = m.Index + m.Length;
        }
        if (cursor < line.Length) parts.Add((false, line[cursor..]));

        // Punctuation.restore with word separator ' ' and strip=False.
        var sb = new StringBuilder();
        string? mark = null;
        foreach (var (isMark, value) in parts)
        {
            if (isMark)
            {
                if (sb.Length > 0 && sb[^1] == ' ') sb.Length--;
                mark = value;
                sb.Append(value);
            }
            else
            {
                string chunk = PhonemizeChunk(value);
                if (chunk.Length > 0)
                {
                    sb.Append(chunk);
                    mark = null;
                }
            }
        }
        if (mark != null && !mark.EndsWith(' ')) sb.Append(' ');
        return sb.ToString();
    }

    private static string PhonemizeChunk(string text)
    {
        // espeak_TextToPhonemes consumes one clause per call; loop until the pointer is null.
        byte[] utf8 = Encoding.UTF8.GetBytes(text + "\0");
        var results = new List<string>();
        var handle = GCHandle.Alloc(utf8, GCHandleType.Pinned);
        try
        {
            IntPtr ptr = handle.AddrOfPinnedObject();
            int phonemeMode = ('_' << 8) | 0x02; // IPA, '_' between phonemes
            while (ptr != IntPtr.Zero)
            {
                IntPtr res = Native.espeak_TextToPhonemes(ref ptr, 1 /* espeakCHARS_UTF8 */, phonemeMode);
                if (res != IntPtr.Zero)
                {
                    string s = Marshal.PtrToStringUTF8(res) ?? "";
                    if (s.Length > 0) results.Add(s);
                }
            }
        }
        finally { handle.Free(); }

        // EspeakBackend._postprocess_line
        string lineOut = string.Join(" ", results).Trim().Replace("\n", " ").Replace("  ", " ");
        if (lineOut.Contains("__")) lineOut = UnderscoresRe.Replace(lineOut, "_");
        lineOut = lineOut.Replace("_ ", " ");
        if (lineOut.Length == 0) return "";
        var words = lineOut.Split(' ').Select(w => w.Trim() + "_").Select(w => w.Replace("_", ""));
        return string.Join(" ", words) + " ";
    }

    private static class Native
    {
        [DllImport("espeak-ng", CallingConvention = CallingConvention.Cdecl)]
        public static extern int espeak_Initialize(int output, int buflength,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string path, int options);

        [DllImport("espeak-ng", CallingConvention = CallingConvention.Cdecl)]
        public static extern int espeak_SetVoiceByName([MarshalAs(UnmanagedType.LPUTF8Str)] string name);

        [DllImport("espeak-ng", CallingConvention = CallingConvention.Cdecl)]
        public static extern IntPtr espeak_TextToPhonemes(ref IntPtr textptr, int textmode, int phonememode);
    }
}
