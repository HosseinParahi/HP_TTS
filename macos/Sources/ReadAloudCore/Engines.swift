import Foundation

public protocol TTSEngine: AnyObject {
    var name: String { get }
    var sampleRate: Int { get }
    /// Speech rate, 0.5 (slow) to 2.0 (fast).
    var speed: Float { get set }
    var backend: Backend { get }
    /// Synthesize one sentence (already split by TextSplitter), including the pause after it.
    func synthesize(_ sentence: String) throws -> [Float]
}

/// Kokoro-82M ONNX (kokoro-onnx export). Port of kokoro_onnx.Kokoro.create for one sentence.
public final class KokoroEngine: TTSEngine {
    public static let maxPhonemes = 510
    private let session: OrtSession
    private let espeak: Espeak
    private let vocab: [Unicode.Scalar: Int64]
    private let voices: [String: Npz.NDArray]
    private var style: [Float] = []
    private var styleRows = 0
    private let tokensInput: String
    private let lock = NSLock()
    public var speed: Float = 1.0
    public var sentencePause: Float = 0.25
    public var clausePause: Float = 0.1
    public private(set) var voice = ""
    public var name: String { "Kokoro (\(voice))" }
    public let sampleRate = 24000
    public var backend: Backend { session.backend }
    public var voiceNames: [String] { voices.keys.sorted() }

    public init(modelPath: String, voicesPath: String, espeakDataParent: String, vocabPath: String,
                voice: String = "af_heart", backend: Backend = .cpu) throws {
        espeak = try Espeak(dataParent: espeakDataParent, voice: "en-us")
        vocab = try Self.loadVocab(vocabPath)
        voices = try Npz.load(voicesPath)
        session = try OrtSession(modelPath: modelPath, backend: backend)
        tokensInput = session.inputNames.contains("input_ids") ? "input_ids" : "tokens"
        try setVoice(voice)
    }

    public static func loadVocab(_ path: String) throws -> [Unicode.Scalar: Int64] {
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Int]
        var v: [Unicode.Scalar: Int64] = [:]
        for (k, id) in obj { if let s = k.unicodeScalars.first, k.unicodeScalars.count == 1 { v[s] = Int64(id) } }
        return v
    }

    /// Switch voice style without reloading the model.
    public func setVoice(_ name: String) throws {
        guard let arr = voices[name] else { throw TTSError.missing("Kokoro voice '\(name)' not found") }
        lock.lock(); defer { lock.unlock() }
        style = arr.data
        styleRows = arr.shape.first ?? 0
        voice = name
    }

    /// Tokenizer.phonemize + the whitespace normalisation in Kokoro._prepare.
    public func phonemize(_ text: String) -> String {
        let ph = espeak.phonemize(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var kept = String.UnicodeScalarView()
        for s in ph.unicodeScalars where vocab[s] != nil { kept.append(s) }
        return String(kept).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public func tokenize(_ phonemes: String) -> [Int64] {
        phonemes.unicodeScalars.compactMap { vocab[$0] }
    }

    public func synthesize(_ sentence: String) throws -> [Float] {
        let phonemes = phonemize(sentence)
        var out: [Float] = []
        for batch in Self.splitPhonemes(phonemes, max: Self.maxPhonemes) {
            let tokens = tokenize(batch)
            if tokens.isEmpty { continue }
            out += AudioUtil.trim(try infer(tokens))
        }
        let pause = TextSplitter.endsSentence(sentence) ? sentencePause : clausePause
        if !out.isEmpty && pause > 0 { out += [Float](repeating: 0, count: Int(pause * Float(sampleRate))) }
        return out
    }

    private func infer(_ tokens: [Int64]) throws -> [Float] {
        let ids = [0] + tokens + [0]
        lock.lock()
        let row = min(tokens.count, styleRows) - 1 // n phonemes use row n-1
        let s = Array(style[(row * 256)..<(row * 256 + 256)])
        lock.unlock()
        return try session.run([
            (tokensInput, .int64(ids, [1, Int64(ids.count)])),
            ("style", .float(s, [1, 256])),
            ("speed", .float([speed], [1])),
        ])
    }

    /// Split at punctuation, then spaces, so each batch has at most `max` phonemes.
    public static func splitPhonemes(_ phonemes: String, max: Int) -> [String] {
        var rest = Array(phonemes.trimmingCharacters(in: .whitespaces).unicodeScalars)
        var out: [String] = []
        func str(_ a: ArraySlice<Unicode.Scalar>) -> String {
            var v = String.UnicodeScalarView(); v.append(contentsOf: a)
            return String(v).trimmingCharacters(in: .whitespaces)
        }
        func lastIndex(_ set: Set<Unicode.Scalar>, before start: Int) -> Int {
            var i = min(start, rest.count - 1)
            while i >= 0 { if set.contains(rest[i]) { return i }; i -= 1 }
            return -1
        }
        while rest.count > max {
            var cut = lastIndex([".", "!", "?", ";", ":", ","], before: max - 1)
            if cut < max / 3 { cut = lastIndex([" "], before: max - 1) }
            if cut <= 0 { cut = max - 1 }
            out.append(str(rest[...cut]))
            rest = Array(str(rest[(cut + 1)...]).unicodeScalars)
        }
        if !rest.isEmpty { out.append(str(rest[...])) }
        return out
    }
}

/// Piper VITS voice (e.g. en_US-lessac-medium).
public final class PiperEngine: TTSEngine {
    private let session: OrtSession
    private let espeak: Espeak
    private let idMap: [Unicode.Scalar: [Int64]]
    private let pad: [Int64], bos: [Int64], eos: [Int64]
    private let scales: [Float]
    private let multiSpeaker: Bool
    public let name: String
    public let sampleRate: Int
    public var sentencePause: Float = 0.2
    public var clausePause: Float = 0.08
    /// Maps to Piper's length_scale (1/speed).
    public var speed: Float = 1.0
    public var backend: Backend { session.backend }

    public init(modelPath: String, espeakDataParent: String, backend: Backend = .cpu) throws {
        let cfg = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: modelPath + ".json"))) as! [String: Any]
        sampleRate = ((cfg["audio"] as? [String: Any])?["sample_rate"] as? Int) ?? 22050
        let raw = cfg["phoneme_id_map"] as! [String: [Int]]
        var m: [Unicode.Scalar: [Int64]] = [:]
        for (k, v) in raw { if k.unicodeScalars.count == 1 { m[k.unicodeScalars.first!] = v.map(Int64.init) } }
        idMap = m
        pad = raw["_"]!.map(Int64.init); bos = raw["^"]!.map(Int64.init); eos = raw["$"]!.map(Int64.init)
        let inf = cfg["inference"] as? [String: Any] ?? [:]
        func f(_ k: String, _ d: Float) -> Float { (inf[k] as? NSNumber)?.floatValue ?? d }
        scales = [f("noise_scale", 0.667), f("length_scale", 1), f("noise_w", 0.8)]
        let voice = (cfg["espeak"] as? [String: Any])?["voice"] as? String ?? "en-us"
        espeak = try Espeak(dataParent: espeakDataParent, voice: voice)
        session = try OrtSession(modelPath: modelPath, backend: backend)
        multiSpeaker = session.inputNames.contains("sid")
        name = "Piper (" + ((modelPath as NSString).lastPathComponent as NSString).deletingPathExtension + ")"
    }

    public func phonemeIds(_ sentence: String) -> [Int64] {
        let ph = espeak.phonemize(sentence).trimmingCharacters(in: .whitespacesAndNewlines)
        var ids = bos + pad
        for s in ph.unicodeScalars { if let id = idMap[s] { ids += id + pad } }
        return ids + eos
    }

    public func synthesize(_ sentence: String) throws -> [Float] {
        let ids = phonemeIds(sentence)
        if ids.count <= 4 { return [] }
        var inputs: [(String, OrtSession.Input)] = [
            ("input", .int64(ids, [1, Int64(ids.count)])),
            ("input_lengths", .int64([Int64(ids.count)], [1])),
            ("scales", .float([scales[0], scales[1] / min(max(speed, 0.5), 2.0), scales[2]], [3])),
        ]
        if multiSpeaker { inputs.append(("sid", .int64([0], [1]))) }
        var audio = try session.run(inputs)
        let pause = TextSplitter.endsSentence(sentence) ? sentencePause : clausePause
        audio += [Float](repeating: 0, count: Int(pause * Float(sampleRate)))
        return audio
    }
}

public enum VoiceKind: String, CaseIterable, Codable, Sendable {
    case kokoro, piper
    public var label: String { self == .kokoro ? "Kokoro (natural)" : "Piper (fast)" }
}

/// Finds models and the Kokoro vocabulary: READALOUD_MODELS, the app bundle's Resources,
/// or (dev builds) the repo's models/ and shared/ folders above the executable or working directory.
public enum ModelLocator {
    public static let kokoroModel = "kokoro-v1.0.int8.onnx"
    public static let kokoroVoices = "voices-v1.0.bin"
    public static let piperModel = "en_US-lessac-medium.onnx"
    public static let vocabFile = "kokoro_vocab.json"

    public struct Paths {
        public let models: String
        public let vocab: String
    }

    public static func find() throws -> Paths {
        let fm = FileManager.default
        func hasModels(_ d: String) -> Bool { fm.fileExists(atPath: d + "/" + kokoroVoices) || fm.fileExists(atPath: d + "/" + piperModel) }
        if let env = ProcessInfo.processInfo.environment["READALOUD_MODELS"], hasModels(env) {
            let vocab = fm.fileExists(atPath: env + "/" + vocabFile) ? env + "/" + vocabFile : try findVocab()
            return Paths(models: env, vocab: vocab)
        }
        if let res = Bundle.main.resourcePath {
            let m = res + "/models"
            if hasModels(m), fm.fileExists(atPath: m + "/" + vocabFile) { return Paths(models: m, vocab: m + "/" + vocabFile) }
        }
        for start in searchRoots() {
            var dir = URL(fileURLWithPath: start)
            while dir.path != "/" {
                let m = dir.appendingPathComponent("models").path
                let v = dir.appendingPathComponent("shared/kokoro/\(vocabFile)").path
                if hasModels(m), fm.fileExists(atPath: v) { return Paths(models: m, vocab: v) }
                dir.deleteLastPathComponent()
            }
        }
        throw TTSError.missing("models folder not found. Run macos/scripts/fetch-deps.sh, or set READALOUD_MODELS.")
    }

    private static func findVocab() throws -> String {
        for start in searchRoots() {
            var dir = URL(fileURLWithPath: start)
            while dir.path != "/" {
                let v = dir.appendingPathComponent("shared/kokoro/\(vocabFile)").path
                if FileManager.default.fileExists(atPath: v) { return v }
                dir.deleteLastPathComponent()
            }
        }
        throw TTSError.missing("\(vocabFile) not found")
    }

    private static func searchRoots() -> [String] {
        [Bundle.main.executableURL?.deletingLastPathComponent().path, FileManager.default.currentDirectoryPath].compactMap { $0 }
    }

    public static func createEngine(_ kind: VoiceKind, kokoroVoice: String = "af_heart", speed: Float = 1.0,
                                    backend: Backend = .cpu, paths: Paths? = nil) throws -> TTSEngine {
        let p = try paths ?? find()
        let engine: TTSEngine
        switch kind {
        case .piper:
            engine = try PiperEngine(modelPath: p.models + "/" + piperModel, espeakDataParent: p.models + "/espeak-ng", backend: backend)
        case .kokoro:
            engine = try KokoroEngine(modelPath: p.models + "/" + kokoroModel, voicesPath: p.models + "/" + kokoroVoices,
                                      espeakDataParent: p.models + "/espeak-ng", vocabPath: p.vocab, voice: kokoroVoice, backend: backend)
        }
        engine.speed = min(max(speed, 0.5), 2.0)
        return engine
    }
}
