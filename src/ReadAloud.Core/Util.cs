using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;

namespace ReadAloud.Core;

/// <summary>Minimal reader for float32 .npz archives (kokoro voices-v1.0.bin).</summary>
public static class Npz
{
    public sealed record Array(int[] Shape, float[] Data);

    public static Dictionary<string, Array> Load(string path)
    {
        var result = new Dictionary<string, Array>();
        using var zip = ZipFile.OpenRead(path);
        foreach (var e in zip.Entries)
        {
            using var s = e.Open();
            using var ms = new MemoryStream();
            s.CopyTo(ms);
            result[Path.GetFileNameWithoutExtension(e.FullName)] = ParseNpy(ms.ToArray());
        }
        return result;
    }

    public static List<string> ListNames(string path)
    {
        using var zip = ZipFile.OpenRead(path);
        return zip.Entries.Select(e => Path.GetFileNameWithoutExtension(e.FullName)).OrderBy(n => n).ToList();
    }

    public static Array ParseNpy(byte[] b)
    {
        if (b[0] != 0x93 || Encoding.ASCII.GetString(b, 1, 5) != "NUMPY") throw new InvalidDataException("not .npy");
        int major = b[6];
        int headerLen, offset;
        if (major == 1) { headerLen = BitConverter.ToUInt16(b, 8); offset = 10; }
        else { headerLen = (int)BitConverter.ToUInt32(b, 8); offset = 12; }
        string header = Encoding.ASCII.GetString(b, offset, headerLen);
        if (!header.Contains("'<f4'")) throw new InvalidDataException("only little-endian float32 supported: " + header);
        if (header.Contains("'fortran_order': True")) throw new InvalidDataException("fortran order not supported");
        var m = Regex.Match(header, @"'shape':\s*\(([^)]*)\)");
        int[] shape = m.Groups[1].Value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(int.Parse).ToArray();
        int start = offset + headerLen;
        var data = new float[(b.Length - start) / 4];
        Buffer.BlockCopy(b, start, data, 0, data.Length * 4);
        return new Array(shape, data);
    }
}

public static class AudioUtil
{
    /// <summary>librosa.effects.trim(top_db=60, frame_length=2048, hop_length=512) as used by kokoro-onnx.</summary>
    public static float[] Trim(float[] y, double topDb = 60, int frameLength = 2048, int hop = 512)
    {
        if (y.Length == 0) return y;
        int pad = frameLength / 2;
        int nFrames = 1 + y.Length / hop;
        var rms = new double[nFrames];
        double max = 0;
        for (int f = 0; f < nFrames; f++)
        {
            int center = f * hop;
            double sum = 0;
            for (int i = center - pad; i < center + pad; i++)
            {
                // librosa pads with constant zeros (center=True, pad_mode="constant")
                if (i >= 0 && i < y.Length) sum += (double)y[i] * y[i];
            }
            rms[f] = Math.Sqrt(sum / frameLength);
            if (rms[f] > max) max = rms[f];
        }
        if (max <= 0) return y;
        double thresh = max * Math.Pow(10, -topDb / 20); // db > -top_db relative to max
        int first = -1, last = -1;
        for (int f = 0; f < nFrames; f++)
            if (rms[f] > thresh) { if (first < 0) first = f; last = f; }
        if (first < 0) return System.Array.Empty<float>();
        int s = first * hop;
        int e = Math.Min(y.Length, (last + 1) * hop);
        return y[s..e];
    }

    public static void WriteWav(string path, float[] samples, int sampleRate)
    {
        using var fs = File.Create(path);
        using var w = new BinaryWriter(fs);
        int dataLen = samples.Length * 2;
        w.Write(Encoding.ASCII.GetBytes("RIFF")); w.Write(36 + dataLen);
        w.Write(Encoding.ASCII.GetBytes("WAVEfmt ")); w.Write(16); w.Write((short)1); w.Write((short)1);
        w.Write(sampleRate); w.Write(sampleRate * 2); w.Write((short)2); w.Write((short)16);
        w.Write(Encoding.ASCII.GetBytes("data")); w.Write(dataLen);
        foreach (var x in samples) w.Write((short)Math.Clamp(x * 32767f, -32768f, 32767f));
    }

    public static byte[] ToPcm16(float[] samples)
    {
        var bytes = new byte[samples.Length * 2];
        for (int i = 0; i < samples.Length; i++)
        {
            short v = (short)Math.Clamp(samples[i] * 32767f, -32768f, 32767f);
            bytes[2 * i] = (byte)v;
            bytes[2 * i + 1] = (byte)(v >> 8);
        }
        return bytes;
    }
}

public static class TextSplitter
{
    private static readonly Regex Abbrev = new(
        @"\b(Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|e\.g|i\.e|a\.m|p\.m|No|Fig|Inc|Ltd|Co)\.$",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    /// <summary>Split text into sentences for streaming; paragraphs always break.</summary>
    public static List<string> Sentences(string text, int maxChars = 400)
    {
        var result = new List<string>();
        foreach (var para in Regex.Split(text.Replace("\r\n", "\n"), @"\n\s*\n|\n(?=\s*[-*•\d]+[.)]?\s)"))
        {
            string p = Regex.Replace(para, @"\s+", " ").Trim();
            if (p.Length == 0) continue;
            var pieces = Regex.Split(p, @"(?<=[.!?…][""'”’)\]]?)\s+(?=[\p{Lu}\p{N}""'“‘(\[])");
            string carry = "";
            foreach (var piece in pieces)
            {
                string s = carry.Length > 0 ? carry + " " + piece : piece;
                if (Abbrev.IsMatch(s)) { carry = s; continue; }
                carry = "";
                result.AddRange(SplitLong(s, maxChars));
            }
            if (carry.Length > 0) result.AddRange(SplitLong(carry, maxChars));
        }
        return result;
    }

    /// <summary>True when the text ends a sentence (so a full sentence pause follows), not a clause.</summary>
    public static bool EndsSentence(string s)
    {
        string t = s.TrimEnd().TrimEnd('"', '\'', '”', '’', ')', ']');
        return t.Length == 0 || t[^1] is '.' or '!' or '?' or '…' || char.IsLetterOrDigit(t[^1]);
    }

    /// <summary>
    /// Sentences, with a long first sentence cut at its first clause break (comma, semicolon,
    /// colon, dash) so the first audio is ready sooner. Later sentences are left whole for prosody.
    /// </summary>
    public static List<string> ForStreaming(string text, int firstMaxChars = 60, int minClauseChars = 15)
    {
        var list = Sentences(text);
        if (list.Count == 0 || list[0].Length <= firstMaxChars) return list;
        string first = list[0];
        var m = Regex.Match(first[minClauseChars..], @"[,;:—–]\s|\s[-—–]\s");
        if (!m.Success) return list;
        int cut = minClauseChars + m.Index + m.Length;
        string head = first[..cut].Trim(), tail = first[cut..].Trim();
        if (tail.Length < minClauseChars) return list;
        list[0] = head;
        list.Insert(1, tail);
        return list;
    }

    private static IEnumerable<string> SplitLong(string s, int max)
    {
        while (s.Length > max)
        {
            int cut = s.LastIndexOfAny(new[] { ';', ':', ',' }, max);
            if (cut < max / 3) cut = s.LastIndexOf(' ', max);
            if (cut <= 0) cut = max;
            yield return s[..(cut + 1)].Trim();
            s = s[(cut + 1)..].Trim();
        }
        if (s.Length > 0) yield return s;
    }
}

/// <summary>Finds the models folder: next to the exe, then any parent folder (dev builds), or READALOUD_MODELS.</summary>
public static class ModelLocator
{
    public const string KokoroModel = "kokoro-v1.0.int8.onnx";
    public const string KokoroVoices = "voices-v1.0.bin";
    public const string PiperModel = "en_US-lessac-medium.onnx";
    public const string EspeakDir = "espeak-ng";

    public static string FindModelsDir()
    {
        var env = Environment.GetEnvironmentVariable("READALOUD_MODELS");
        if (!string.IsNullOrEmpty(env) && Directory.Exists(env)) return env;
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null)
        {
            var cand = Path.Combine(dir.FullName, "models");
            if (File.Exists(Path.Combine(cand, KokoroVoices)) || File.Exists(Path.Combine(cand, PiperModel))) return cand;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException(
            "models folder not found. Run scripts\\fetch-models.ps1, or set READALOUD_MODELS.");
    }

    public static ITtsEngine CreateEngine(string voice, string? modelsDir = null, string kokoroVoice = "af_heart", float speed = 1.0f)
    {
        modelsDir ??= FindModelsDir();
        string espeak = Path.Combine(modelsDir, EspeakDir);
        ITtsEngine engine = voice.ToLowerInvariant() switch
        {
            "piper" => new PiperEngine(Path.Combine(modelsDir, PiperModel), espeak),
            _ => new KokoroEngine(Path.Combine(modelsDir, KokoroModel), Path.Combine(modelsDir, KokoroVoices), espeak, kokoroVoice),
        };
        engine.Speed = Math.Clamp(speed, 0.5f, 2.0f);
        return engine;
    }
}
