import CEspeak
import Foundation

/// espeak-ng text-to-IPA, ported from the Python `phonemizer` EspeakBackend
/// (preserve_punctuation=True, with_stress=True, strip=False) that kokoro-onnx uses.
/// Same algorithm as the Windows app's Espeak.cs. espeak-ng keeps process-global state,
/// so every call is serialized.
public final class Espeak {
    private static let gate = NSLock()
    private static var initialized = false
    private static var currentVoice: String?

    // phonemizer's default marks; '.' and ',' only count when not between digits.
    private static let marksRe = try! NSRegularExpression(
        pattern: #"(\s*(?:[;:!?¡¿—…"«»“”(){}\[\]]|(?<![0-9])[,.]|[,.](?![0-9]))+\s*)+"#)
    private static let underscoresRe = try! NSRegularExpression(pattern: "_+")

    public let voice: String

    /// - Parameter dataParent: the directory that *contains* `espeak-ng-data`.
    public init(dataParent: String, voice: String = "en-us") throws {
        self.voice = voice
        Self.gate.lock()
        defer { Self.gate.unlock() }
        if !Self.initialized {
            guard FileManager.default.fileExists(atPath: (dataParent as NSString).appendingPathComponent("espeak-ng-data")) else {
                throw TTSError.missing("espeak-ng-data not found under \(dataParent)")
            }
            let sr = espeak_Initialize(0x02 /* AUDIO_OUTPUT_SYNCHRONOUS */, 0, dataParent, 0)
            guard sr > 0 else { throw TTSError.failed("espeak_Initialize failed (\(sr))") }
            Self.initialized = true
        }
        try Self.select(voice)
    }

    private static func select(_ voice: String) throws {
        if currentVoice != voice {
            let rc = espeak_SetVoiceByName(voice)
            guard rc == 0 else { throw TTSError.failed("espeak_SetVoiceByName(\(voice)) failed (\(rc))") }
            currentVoice = voice
        }
    }

    /// Phonemize like phonemizer.phonemize(text, preserve_punctuation=True, with_stress=True).
    public func phonemize(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        Self.gate.lock()
        defer { Self.gate.unlock() }
        try? Self.select(voice)
        return lines.map(Self.phonemizeLine).joined(separator: "\n")
    }

    private static func phonemizeLine(_ line: String) -> String {
        // Punctuation.preserve: chunks of text between marks, marks kept verbatim.
        let ns = line as NSString
        var parts: [(isMark: Bool, value: String)] = []
        var cursor = 0
        for m in marksRe.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                parts.append((false, ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))))
            }
            parts.append((true, ns.substring(with: m.range)))
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length { parts.append((false, ns.substring(from: cursor))) }

        // Punctuation.restore with word separator ' ' and strip=False.
        var out = ""
        var mark: String?
        for (isMark, value) in parts {
            if isMark {
                if out.hasSuffix(" ") { out.removeLast() }
                mark = value
                out += value
            } else {
                let chunk = phonemizeChunk(value)
                if !chunk.isEmpty {
                    out += chunk
                    mark = nil
                }
            }
        }
        if let mark, !mark.hasSuffix(" ") { out += " " }
        return out
    }

    private static func phonemizeChunk(_ text: String) -> String {
        // espeak_TextToPhonemes consumes one clause per call; loop until the pointer is null.
        var results: [String] = []
        let utf8 = Array(text.utf8CString)
        utf8.withUnsafeBufferPointer { buf in
            var ptr: UnsafeRawPointer? = UnsafeRawPointer(buf.baseAddress!)
            let phonemeMode = Int32((Int(UInt8(ascii: "_")) << 8) | 0x02) // IPA, '_' between phonemes
            while ptr != nil {
                if let res = espeak_TextToPhonemes(&ptr, 1 /* espeakCHARS_UTF8 */, phonemeMode) {
                    let s = String(cString: res)
                    if !s.isEmpty { results.append(s) }
                }
            }
        }
        // EspeakBackend._postprocess_line
        var lineOut = results.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        if lineOut.contains("__") {
            lineOut = underscoresRe.stringByReplacingMatches(
                in: lineOut, range: NSRange(location: 0, length: (lineOut as NSString).length), withTemplate: "_")
        }
        lineOut = lineOut.replacingOccurrences(of: "_ ", with: " ")
        if lineOut.isEmpty { return "" }
        let words = lineOut.components(separatedBy: " ").map {
            ($0.trimmingCharacters(in: .whitespaces) + "_").replacingOccurrences(of: "_", with: "")
        }
        return words.joined(separator: " ") + " "
    }
}

public enum TTSError: Error, CustomStringConvertible {
    case missing(String)
    case failed(String)
    public var description: String {
        switch self {
        case let .missing(s), let .failed(s): return s
        }
    }
}
