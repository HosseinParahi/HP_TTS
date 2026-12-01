using System.Collections.Concurrent;
using System.Diagnostics;
using NAudio.Wave;
using ReadAloud.Core;

namespace ReadAloud;

/// <summary>
/// Streams speech: sentence N+1 is synthesized while sentence N plays.
/// One Speak() at a time; Stop() cancels synthesis and playback.
/// </summary>
public sealed class Speaker : IDisposable
{
    private readonly object _lock = new();
    private ITtsEngine _engine;
    private CancellationTokenSource? _cts;
    private WaveOutEvent? _out;
    private Task? _producer;
    public int Lookahead { get; set; } = 2; // sentences synthesized ahead of playback

    public event Action? Started;
    public event Action? Finished;
    public event Action<Exception>? Failed;
    /// <summary>Seconds from Speak() to the first audio handed to the device.</summary>
    public double LastTimeToFirstAudio { get; private set; }

    public Speaker(ITtsEngine engine) => _engine = engine;

    public bool IsSpeaking { get; private set; }

    public void SetEngine(ITtsEngine engine)
    {
        Stop();
        ITtsEngine old;
        lock (_lock) { old = _engine; _engine = engine; }
        lock (old) old.Dispose(); // waits for an in-flight Synthesize on the old engine
    }

    public ITtsEngine Engine { get { lock (_lock) return _engine; } }

    public void Speak(string text)
    {
        Stop();
        var sentences = TextSplitter.ForStreaming(text);
        if (sentences.Count == 0) return;

        var cts = new CancellationTokenSource();
        var engine = Engine;
        var queue = new ChunkQueueProvider(new WaveFormat(engine.SampleRate, 16, 1));
        var output = new WaveOutEvent { DesiredLatency = 150, NumberOfBuffers = 3 };
        output.Init(queue);
        var sw = Stopwatch.StartNew();
        bool firstAudio = false;

        lock (_lock) { _cts = cts; _out = output; IsSpeaking = true; }
        queue.Drained += () =>
        {
            // all synthesized audio has been played
            ThreadPool.QueueUserWorkItem(_ => { if (!cts.IsCancellationRequested) StopInternal(cts, finished: true); });
        };

        _producer = Task.Run(() =>
        {
            try
            {
                foreach (var s in sentences)
                {
                    while (queue.PendingChunks >= Lookahead && !cts.IsCancellationRequested) Thread.Sleep(20);
                    if (cts.IsCancellationRequested) return;
                    float[] audio;
                    lock (engine) audio = engine.Synthesize(s);
                    if (cts.IsCancellationRequested) return;
                    if (audio.Length == 0) continue;
                    queue.Enqueue(AudioUtil.ToPcm16(audio));
                    if (!firstAudio)
                    {
                        firstAudio = true;
                        LastTimeToFirstAudio = sw.Elapsed.TotalSeconds;
                        output.Play();
                        Started?.Invoke();
                    }
                }
                if (!firstAudio) { StopInternal(cts, finished: true); return; }
                queue.Complete();
            }
            catch (Exception ex)
            {
                StopInternal(cts, finished: false);
                Failed?.Invoke(ex);
            }
        });
    }

    public void Stop()
    {
        CancellationTokenSource? cts;
        lock (_lock) cts = _cts;
        if (cts != null) StopInternal(cts, finished: false);
    }

    private void StopInternal(CancellationTokenSource cts, bool finished)
    {
        WaveOutEvent? output = null;
        lock (_lock)
        {
            if (_cts != cts) return; // a newer Speak() already replaced it
            cts.Cancel();
            output = _out;
            _out = null;
            _cts = null;
            IsSpeaking = false;
        }
        try { output?.Stop(); output?.Dispose(); } catch { /* device already gone */ }
        if (finished) Finished?.Invoke();
    }

    public void Dispose()
    {
        Stop();
        Engine.Dispose();
    }

    /// <summary>PCM chunk queue; plays silence while waiting for the next sentence.</summary>
    private sealed class ChunkQueueProvider : IWaveProvider
    {
        private readonly ConcurrentQueue<byte[]> _chunks = new();
        private byte[]? _current;
        private int _offset;
        private volatile bool _complete;
        private bool _drainedRaised;
        public WaveFormat WaveFormat { get; }
        public event Action? Drained;
        public int PendingChunks => _chunks.Count + (_current != null ? 1 : 0);

        public ChunkQueueProvider(WaveFormat format) => WaveFormat = format;
        public void Enqueue(byte[] pcm) => _chunks.Enqueue(pcm);
        public void Complete() => _complete = true;

        public int Read(byte[] buffer, int offset, int count)
        {
            int written = 0;
            while (written < count)
            {
                if (_current == null || _offset >= _current.Length)
                {
                    if (!_chunks.TryDequeue(out _current)) { _current = null; break; }
                    _offset = 0;
                }
                int n = Math.Min(count - written, _current.Length - _offset);
                Buffer.BlockCopy(_current, _offset, buffer, offset + written, n);
                _offset += n;
                written += n;
            }
            if (written < count)
            {
                Array.Clear(buffer, offset + written, count - written);
                if (_complete && _chunks.IsEmpty && !_drainedRaised)
                {
                    _drainedRaised = true;
                    Drained?.Invoke();
                }
            }
            return count; // keep the device running (silence) until Stop
        }
    }
}
