using System.Text.Json;
using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace ReadAloud.Core;

/// <summary>One synthesized piece of speech (mono float samples).</summary>
public sealed record AudioChunk(float[] Samples, int SampleRate, string Text);

public interface ITtsEngine : IDisposable
{
    string Name { get; }
    int SampleRate { get; }
    /// <summary>Synthesize one sentence (already split by <see cref="TextSplitter"/>).</summary>
    float[] Synthesize(string sentence);
    /// <summary>Speech rate, 0.5 (slow) to 2.0 (fast).</summary>
    float Speed { get; set; }
}

internal static class Ort
{
    public static InferenceSession CreateCpuSession(string modelPath)
    {
        var so = new SessionOptions
        {
            GraphOptimizationLevel = GraphOptimizationLevel.ORT_ENABLE_ALL,
            LogSeverityLevel = OrtLoggingLevel.ORT_LOGGING_LEVEL_ERROR,
        };
        so.AppendExecutionProvider_CPU();
        return new InferenceSession(modelPath, so);
    }
}

/// <summary>Kokoro-82M ONNX (kokoro-onnx export). Port of kokoro_onnx.Kokoro.create for one sentence.</summary>
public sealed class KokoroEngine : ITtsEngine
{
    public const int MaxPhonemes = 510;
    private readonly InferenceSession _session;
    private readonly Espeak _espeak;
    private readonly Dictionary<string, int> _vocab;
    private readonly Dictionary<string, Npz.Array> _voices;
    private float[] _voice; // [rows, 256]
    private int _voiceRows;
    private readonly string _tokensInput;
    public float Speed { get; set; } = 1.0f;
    public float SentencePause { get; set; } = 0.25f;
    public float ClausePause { get; set; } = 0.1f;
    public string Name { get; private set; }
    public int SampleRate => 24000;
    public IReadOnlyList<string> Voices => _voices.Keys.OrderBy(k => k).ToList();
    public string Voice { get; private set; }

    public KokoroEngine(string modelPath, string voicesPath, string espeakDir, string voice = "af_heart")
    {
        _espeak = new Espeak(espeakDir, "en-us");
        _vocab = LoadVocab();
        _voices = Npz.Load(voicesPath);
        _voice = Array.Empty<float>();
        Voice = Name = "";
        SetVoice(voice);
        _session = Ort.CreateCpuSession(modelPath);
        _tokensInput = _session.InputMetadata.ContainsKey("input_ids") ? "input_ids" : "tokens";
    }

    /// <summary>Switch voice style without reloading the model.</summary>
    public void SetVoice(string voice)
    {
        if (!_voices.TryGetValue(voice, out var arr))
            throw new ArgumentException($"Voice '{voice}' not found");
        lock (this)
        {
            _voice = arr.Data;
            _voiceRows = arr.Shape[0];
            Voice = voice;
            Name = $"Kokoro ({voice})";
        }
    }

    public static Dictionary<string, int> LoadVocab()
    {
        using var s = typeof(KokoroEngine).Assembly.GetManifestResourceStream("kokoro_vocab.json")!;
        return JsonSerializer.Deserialize<Dictionary<string, int>>(s)!;
    }

    /// <summary>Tokenizer.phonemize + the whitespace normalisation in Kokoro._prepare.</summary>
    public string Phonemize(string text)
    {
        string ph = _espeak.Phonemize(text.Trim());
        var kept = new System.Text.StringBuilder(ph.Length);
        foreach (var r in ph.EnumerateRunes())
        {
            string c = r.ToString();
            if (_vocab.ContainsKey(c)) kept.Append(c);
        }
        return string.Join(" ", kept.ToString().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    public List<int> Tokenize(string phonemes)
    {
        var ids = new List<int>(phonemes.Length);
        foreach (var r in phonemes.EnumerateRunes())
            if (_vocab.TryGetValue(r.ToString(), out int id)) ids.Add(id);
        return ids;
    }

    public float[] Synthesize(string sentence)
    {
        string phonemes = Phonemize(sentence);
        var output = new List<float>();
        foreach (var batch in SplitPhonemes(phonemes, MaxPhonemes))
        {
            var tokens = Tokenize(batch);
            if (tokens.Count == 0) continue;
            float[] audio = Infer(tokens);
            output.AddRange(AudioUtil.Trim(audio));
        }
        float pause = TextSplitter.EndsSentence(sentence) ? SentencePause : ClausePause;
        if (output.Count > 0 && pause > 0)
            output.AddRange(new float[(int)(pause * SampleRate)]);
        return output.ToArray();
    }

    private float[] Infer(List<int> tokens)
    {
        var ids = new long[tokens.Count + 2];
        for (int i = 0; i < tokens.Count; i++) ids[i + 1] = tokens[i];
        int row = Math.Min(tokens.Count, _voiceRows) - 1; // n phonemes use row n-1
        var style = new float[256];
        Array.Copy(_voice, row * 256, style, 0, 256);

        var inputs = new List<NamedOnnxValue>
        {
            NamedOnnxValue.CreateFromTensor(_tokensInput, new DenseTensor<long>(ids, new[] { 1, ids.Length })),
            NamedOnnxValue.CreateFromTensor("style", new DenseTensor<float>(style, new[] { 1, 256 })),
            NamedOnnxValue.CreateFromTensor("speed", new DenseTensor<float>(new[] { Speed }, new[] { 1 })),
        };
        using var results = _session.Run(inputs);
        return results.First().AsEnumerable<float>().ToArray();
    }

    /// <summary>Split at punctuation, then spaces, so each batch has at most max phonemes.</summary>
    public static IEnumerable<string> SplitPhonemes(string phonemes, int max)
    {
        string rest = phonemes.Trim();
        while (rest.Length > max)
        {
            int cut = rest.LastIndexOfAny(new[] { '.', '!', '?', ';', ':', ',' }, max - 1);
            if (cut < max / 3) cut = rest.LastIndexOf(' ', max - 1);
            if (cut <= 0) cut = max - 1;
            yield return rest[..(cut + 1)].Trim();
            rest = rest[(cut + 1)..].Trim();
        }
        if (rest.Length > 0) yield return rest;
    }

    public void Dispose() => _session.Dispose();
}

/// <summary>Piper VITS voice (e.g. en_US-lessac-medium).</summary>
public sealed class PiperEngine : ITtsEngine
{
    private readonly InferenceSession _session;
    private readonly Espeak _espeak;
    private readonly Dictionary<string, int[]> _idMap;
    private readonly float[] _scales;
    private readonly bool _multiSpeaker;
    public string Name { get; }
    public int SampleRate { get; }
    public float SentencePause { get; set; } = 0.2f;
    public float ClausePause { get; set; } = 0.08f;
    /// <summary>Maps to Piper's length_scale (1/speed).</summary>
    public float Speed { get; set; } = 1.0f;

    public PiperEngine(string modelPath, string espeakDir)
    {
        using var doc = JsonDocument.Parse(File.ReadAllText(modelPath + ".json"));
        var root = doc.RootElement;
        SampleRate = root.GetProperty("audio").GetProperty("sample_rate").GetInt32();
        _idMap = root.GetProperty("phoneme_id_map").EnumerateObject()
            .ToDictionary(p => p.Name, p => p.Value.EnumerateArray().Select(e => e.GetInt32()).ToArray());
        float ns = 0.667f, ls = 1f, nw = 0.8f;
        if (root.TryGetProperty("inference", out var inf))
        {
            if (inf.TryGetProperty("noise_scale", out var a)) ns = a.GetSingle();
            if (inf.TryGetProperty("length_scale", out var b)) ls = b.GetSingle();
            if (inf.TryGetProperty("noise_w", out var c)) nw = c.GetSingle();
        }
        _scales = new[] { ns, ls, nw };
        string voice = root.TryGetProperty("espeak", out var es) && es.TryGetProperty("voice", out var v) ? v.GetString()! : "en-us";
        _espeak = new Espeak(espeakDir, voice);
        _session = Ort.CreateCpuSession(modelPath);
        _multiSpeaker = _session.InputMetadata.ContainsKey("sid");
        Name = "Piper (" + Path.GetFileNameWithoutExtension(modelPath) + ")";
    }

    public long[] PhonemeIds(string sentence)
    {
        string ph = _espeak.Phonemize(sentence).Trim();
        var ids = new List<int>();
        ids.AddRange(_idMap["^"]); ids.AddRange(_idMap["_"]);
        foreach (var r in ph.EnumerateRunes())
            if (_idMap.TryGetValue(r.ToString(), out var id)) { ids.AddRange(id); ids.AddRange(_idMap["_"]); }
        ids.AddRange(_idMap["$"]);
        return ids.Select(i => (long)i).ToArray();
    }

    public float[] Synthesize(string sentence)
    {
        var ids = PhonemeIds(sentence);
        if (ids.Length <= 4) return Array.Empty<float>();
        var inputs = new List<NamedOnnxValue>
        {
            NamedOnnxValue.CreateFromTensor("input", new DenseTensor<long>(ids, new[] { 1, ids.Length })),
            NamedOnnxValue.CreateFromTensor("input_lengths", new DenseTensor<long>(new long[] { ids.Length }, new[] { 1 })),
            NamedOnnxValue.CreateFromTensor("scales", new DenseTensor<float>(
                new[] { _scales[0], _scales[1] / Math.Clamp(Speed, 0.5f, 2.0f), _scales[2] }, new[] { 3 })),
        };
        if (_multiSpeaker)
            inputs.Add(NamedOnnxValue.CreateFromTensor("sid", new DenseTensor<long>(new long[] { 0 }, new[] { 1 })));
        using var results = _session.Run(inputs);
        var audio = results.First().AsEnumerable<float>();
        float pause = TextSplitter.EndsSentence(sentence) ? SentencePause : ClausePause;
        return audio.Concat(new float[(int)(pause * SampleRate)]).ToArray();
    }

    public void Dispose() => _session.Dispose();
}

