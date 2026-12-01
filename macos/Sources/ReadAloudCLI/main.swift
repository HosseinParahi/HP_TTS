import Foundation
import ReadAloudCore

// readaloud-cli: development and test tool for the macOS TTS core.
//   readaloud-cli parity [reference.json]          tokens must match shared/kokoro/kokoro_reference.json
//   readaloud-cli synth "text" [-o out.wav] [--voice kokoro|piper] [--backend cpu|coreml] [--speed 1.0]
//   readaloud-cli bench [--voice kokoro|piper] [--backend cpu|coreml] [--texts shared/texts.json]

func arg(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
    return a[i + 1]
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func repoFile(_ rel: String) -> String {
    var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while dir.path != "/" {
        let f = dir.appendingPathComponent(rel).path
        if FileManager.default.fileExists(atPath: f) { return f }
        dir.deleteLastPathComponent()
    }
    fail("\(rel) not found above the current directory")
}

let cmd = CommandLine.arguments.dropFirst().first ?? "help"
let voice = VoiceKind(rawValue: arg("--voice") ?? "kokoro") ?? .kokoro
let backend = Backend(rawValue: arg("--backend") ?? "cpu") ?? .cpu
let speed = Float(arg("--speed") ?? "1.0") ?? 1.0

do {
    switch cmd {
    case "parity":
        let refPath = CommandLine.arguments.count > 2 && !CommandLine.arguments[2].hasPrefix("-")
            ? CommandLine.arguments[2] : repoFile("shared/kokoro/kokoro_reference.json")
        let ref = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: refPath))) as! [[String: Any]]
        let k = try ModelLocator.createEngine(.kokoro) as! KokoroEngine
        var bad = 0
        for item in ref {
            let text = item["text"] as! String
            let expPh = item["phonemes"] as! String
            let expTok = (item["tokens"] as! [Int]).map(Int64.init)
            let ph = k.phonemize(text)
            let tok = k.tokenize(ph)
            if ph == expPh && tok == expTok {
                print("ok    \(text)")
            } else {
                bad += 1
                print("DIFF  \(text)\n  expected: \(expPh)\n  got:      \(ph)")
            }
        }
        print("\(ref.count - bad)/\(ref.count) sentences match")
        exit(bad == 0 ? 0 : 1)

    case "synth":
        guard CommandLine.arguments.count > 2 else { fail("usage: readaloud-cli synth \"text\" [-o out.wav]") }
        let text = CommandLine.arguments[2]
        let out = arg("-o") ?? "out.wav"
        let t0 = Date()
        let engine = try ModelLocator.createEngine(voice, speed: speed, backend: backend)
        let load = Date().timeIntervalSince(t0)
        var audio: [Float] = []
        var ttfa: Double?
        let t1 = Date()
        for s in TextSplitter.forStreaming(text) {
            audio += try engine.synthesize(s)
            if ttfa == nil { ttfa = Date().timeIntervalSince(t1) }
        }
        let total = Date().timeIntervalSince(t1)
        try AudioUtil.writeWav(out, samples: audio, sampleRate: engine.sampleRate)
        let dur = Double(audio.count) / Double(engine.sampleRate)
        print(String(format: "%@ [%@] load %.2fs, first audio %.3fs, %.2fs for %.1fs audio (RTF %.3f) -> %@",
                     engine.name, backend.label, load, ttfa ?? 0, total, dur, total / max(dur, 0.001), out))

    case "bench":
        let textsPath = arg("--texts") ?? repoFile("shared/texts.json")
        let texts = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: textsPath))) as! [String: String]
        let t0 = Date()
        let engine = try ModelLocator.createEngine(voice, backend: backend)
        let load = Date().timeIntervalSince(t0)
        let w = Date()
        _ = try engine.synthesize("Warm up.")
        print(String(format: "%@ [%@] session load %.2fs, warm-up %.2fs", engine.name, backend.label, load, Date().timeIntervalSince(w)))
        for name in ["short", "paragraph", "long"] {
            guard let text = texts[name] else { continue }
            let sentences = TextSplitter.forStreaming(text)
            var n = 0
            var ttfa: Double?
            let t = Date()
            for s in sentences {
                n += try engine.synthesize(s).count
                if ttfa == nil { ttfa = Date().timeIntervalSince(t) }
            }
            let total = Date().timeIntervalSince(t)
            let dur = Double(n) / Double(engine.sampleRate)
            print(String(format: "  %-9@ %2d chunks  first audio %.3fs  total %.2fs  audio %.1fs  RTF %.3f",
                         name, sentences.count, ttfa ?? 0, total, dur, total / dur))
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "  peak memory %.0f MB", Double(usage.ru_maxrss) / 1_048_576))

    default:
        print("""
        readaloud-cli parity [reference.json]
        readaloud-cli synth "text" [-o out.wav] [--voice kokoro|piper] [--backend cpu|coreml] [--speed 1.0]
        readaloud-cli bench [--voice kokoro|piper] [--backend cpu|coreml] [--texts shared/texts.json]
        """)
    }
} catch {
    fail("error: \(error)")
}
