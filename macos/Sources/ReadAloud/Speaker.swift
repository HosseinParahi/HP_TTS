import AVFoundation
import ReadAloudCore

/// Streams speech: sentence N+1 is synthesized while sentence N plays.
/// One speak() at a time; stop() cancels synthesis and playback.
final class Speaker {
    private let lock = NSLock()
    private var generation = 0
    private var audio: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private let synthQueue = DispatchQueue(label: "readaloud.synth", qos: .userInitiated)
    var lookahead = 2 // sentences synthesized ahead of playback

    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?
    var onError: ((Error) -> Void)?
    /// Seconds from speak() to the first audio handed to the output.
    private(set) var lastTimeToFirstAudio: Double = 0
    private(set) var isSpeaking = false

    /// The engine is used only from synthQueue.
    private var engine: TTSEngine?

    func setEngine(_ e: TTSEngine) {
        stop()
        synthQueue.async { self.engine = e }
    }

    func speak(_ text: String) {
        stop()
        let sentences = TextSplitter.forStreaming(text)
        guard !sentences.isEmpty else { return }
        lock.lock()
        generation += 1
        let gen = generation
        isSpeaking = true
        lock.unlock()
        let t0 = Date()

        synthQueue.async { [self] in
            guard let engine else { fail(gen, TTSError.missing("voice not loaded")); return }
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(engine.sampleRate), channels: 1)!
            let av = AVAudioEngine()
            let node = AVAudioPlayerNode()
            av.attach(node)
            av.connect(node, to: av.mainMixerNode, format: format)
            let pending = DispatchSemaphore(value: lookahead)
            var scheduled = 0
            var played = 0
            var started = false
            do {
                try av.start()
            } catch { fail(gen, error); return }
            lock.lock()
            guard gen == generation else { lock.unlock(); av.stop(); return }
            audio = av; player = node
            lock.unlock()

            for s in sentences {
                pending.wait() // at most `lookahead` buffers queued but not yet played
                guard isCurrent(gen) else { return }
                let samples: [Float]
                do { samples = try engine.synthesize(s) } catch { fail(gen, error); return }
                guard isCurrent(gen) else { return }
                guard !samples.isEmpty, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
                else { pending.signal(); continue }
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                scheduled += 1
                node.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    pending.signal()
                    self?.synthQueue.async {
                        played += 1
                        if played == scheduled, self?.doneScheduling == gen { self?.finish(gen) }
                    }
                }
                if !started {
                    started = true
                    lastTimeToFirstAudio = Date().timeIntervalSince(t0)
                    node.play()
                    DispatchQueue.main.async { self.onStart?() }
                }
            }
            doneScheduling = gen
            if scheduled == 0 || played == scheduled { finish(gen) }
        }
    }

    /// Generation whose sentences have all been scheduled (touched only on synthQueue).
    private var doneScheduling = -1

    private func isCurrent(_ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return gen == generation
    }

    private func finish(_ gen: Int) {
        guard tearDown(gen) else { return }
        DispatchQueue.main.async { self.onFinish?() }
    }

    private func fail(_ gen: Int, _ error: Error) {
        guard tearDown(gen) else { return }
        DispatchQueue.main.async { self.onError?(error); self.onFinish?() }
    }

    /// Stops audio if `gen` is still current. Returns false if a newer speak()/stop() already did.
    private func tearDown(_ gen: Int) -> Bool {
        lock.lock()
        guard gen == generation, isSpeaking else { lock.unlock(); return false }
        let (av, node) = (audio, player)
        audio = nil; player = nil
        isSpeaking = false
        lock.unlock()
        node?.stop()
        av?.stop()
        return true
    }

    func stop() {
        lock.lock()
        let wasSpeaking = isSpeaking
        generation += 1
        let (av, node) = (audio, player)
        audio = nil; player = nil
        isSpeaking = false
        lock.unlock()
        // player.stop() fires pending completion handlers, which releases a waiting producer.
        node?.stop()
        av?.stop()
        if wasSpeaking { DispatchQueue.main.async { self.onFinish?() } }
    }

    /// Runs `body` on the synthesis queue (e.g. to change engine settings between sentences).
    func withEngine(_ body: @escaping (TTSEngine) -> Void) {
        synthQueue.async { if let e = self.engine { body(e) } }
    }
}
