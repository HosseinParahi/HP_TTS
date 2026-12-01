import Compression
import Foundation

/// Minimal reader for float32 .npz archives (kokoro voices-v1.0.bin): a zip of .npy files.
public enum Npz {
    public struct NDArray {
        public let shape: [Int]
        public let data: [Float]
    }

    public static func load(_ path: String) throws -> [String: NDArray] {
        var out: [String: NDArray] = [:]
        for (name, bytes) in try ZipReader.entries(path) {
            out[(name as NSString).deletingPathExtension] = try parseNpy(bytes)
        }
        return out
    }

    public static func parseNpy(_ b: Data) throws -> NDArray {
        let bytes = [UInt8](b)
        guard bytes.count > 10, bytes[0] == 0x93, String(bytes: bytes[1...5], encoding: .ascii) == "NUMPY" else {
            throw TTSError.failed("not a .npy file")
        }
        let headerLen: Int, offset: Int
        if bytes[6] == 1 {
            headerLen = Int(bytes[8]) | Int(bytes[9]) << 8; offset = 10
        } else {
            headerLen = Int(bytes[8]) | Int(bytes[9]) << 8 | Int(bytes[10]) << 16 | Int(bytes[11]) << 24; offset = 12
        }
        let header = String(bytes: bytes[offset..<(offset + headerLen)], encoding: .ascii) ?? ""
        guard header.contains("'<f4'") else { throw TTSError.failed("only little-endian float32 supported: \(header)") }
        guard !header.contains("'fortran_order': True") else { throw TTSError.failed("fortran order not supported") }
        guard let r = header.range(of: #"'shape':\s*\(([^)]*)\)"#, options: .regularExpression) else {
            throw TTSError.failed("no shape in npy header")
        }
        let inner = header[r].drop(while: { $0 != "(" }).dropFirst().dropLast()
        let shape = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let start = offset + headerLen
        let count = (bytes.count - start) / 4
        var data = [Float](repeating: 0, count: count)
        data.withUnsafeMutableBytes { dst in
            bytes.withUnsafeBytes { src in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[start..<(start + count * 4)]))
            }
        }
        return NDArray(shape: shape, data: data)
    }
}

/// Reads every file of a zip archive (stored or deflated) via its central directory.
enum ZipReader {
    static func entries(_ path: String) throws -> [(String, Data)] {
        let d = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        func u16(_ o: Int) -> Int { Int(d[d.startIndex + o]) | Int(d[d.startIndex + o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // End of central directory record
        var eocd = d.count - 22
        while eocd >= 0 && u32(eocd) != 0x0605_4b50 { eocd -= 1 }
        guard eocd >= 0 else { throw TTSError.failed("not a zip file: \(path)") }
        let total = u16(eocd + 10)
        var p = u32(eocd + 16)
        var result: [(String, Data)] = []
        for _ in 0..<total {
            guard u32(p) == 0x0201_4b50 else { throw TTSError.failed("bad zip central directory") }
            let method = u16(p + 10)
            var csize = u32(p + 20), usize = u32(p + 24)
            let nlen = u16(p + 28), xlen = u16(p + 30), clen = u16(p + 32)
            var local = u32(p + 42)
            let name = String(decoding: d[(d.startIndex + p + 46)..<(d.startIndex + p + 46 + nlen)], as: UTF8.self)
            // ZIP64 extra field (numpy writes it for large archives)
            if csize == 0xFFFF_FFFF || usize == 0xFFFF_FFFF || local == 0xFFFF_FFFF {
                var x = p + 46 + nlen
                let xend = x + xlen
                while x + 4 <= xend {
                    let id = u16(x), sz = u16(x + 2)
                    if id == 0x0001 {
                        var q = x + 4
                        func u64(_ o: Int) -> Int { u32(o) | u32(o + 4) << 32 }
                        if usize == 0xFFFF_FFFF { usize = u64(q); q += 8 }
                        if csize == 0xFFFF_FFFF { csize = u64(q); q += 8 }
                        if local == 0xFFFF_FFFF { local = u64(q) }
                    }
                    x += 4 + sz
                }
            }
            let dataStart = local + 30 + u16(local + 26) + u16(local + 28)
            let raw = d.subdata(in: (d.startIndex + dataStart)..<(d.startIndex + dataStart + csize))
            switch method {
            case 0: result.append((name, raw))
            case 8: result.append((name, try inflate(raw, size: usize)))
            default: throw TTSError.failed("unsupported zip method \(method)")
            }
            p += 46 + nlen + xlen + clen
        }
        return result
    }

    private static func inflate(_ src: Data, size: Int) throws -> Data {
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            src.withUnsafeBytes { s in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw TTSError.failed("inflate failed") }
        return out
    }
}

public enum AudioUtil {
    /// librosa.effects.trim(top_db=60, frame_length=2048, hop_length=512) as used by kokoro-onnx.
    public static func trim(_ y: [Float], topDb: Double = 60, frameLength: Int = 2048, hop: Int = 512) -> [Float] {
        if y.isEmpty { return y }
        let pad = frameLength / 2
        let nFrames = 1 + y.count / hop
        var rms = [Double](repeating: 0, count: nFrames)
        var maxV = 0.0
        y.withUnsafeBufferPointer { yp in
            for f in 0..<nFrames {
                let center = f * hop
                let lo = max(0, center - pad), hi = min(y.count, center + pad)
                var sum = 0.0
                if lo < hi { for i in lo..<hi { let v = Double(yp[i]); sum += v * v } }
                rms[f] = (sum / Double(frameLength)).squareRoot()
                if rms[f] > maxV { maxV = rms[f] }
            }
        }
        if maxV <= 0 { return y }
        let thresh = maxV * pow(10, -topDb / 20)
        var first = -1, last = -1
        for f in 0..<nFrames where rms[f] > thresh {
            if first < 0 { first = f }
            last = f
        }
        if first < 0 { return [] }
        let s = first * hop, e = min(y.count, (last + 1) * hop)
        return Array(y[s..<e])
    }

    public static func writeWav(_ path: String, samples: [Float], sampleRate: Int) throws {
        var d = Data()
        func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let dataLen = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); le(36 + dataLen)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); le(UInt32(16)); le(UInt16(1)); le(UInt16(1))
        le(UInt32(sampleRate)); le(UInt32(sampleRate * 2)); le(UInt16(2)); le(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); le(dataLen)
        for x in samples { le(Int16(max(-32768, min(32767, x * 32767)))) }
        try d.write(to: URL(fileURLWithPath: path))
    }
}

public enum TextSplitter {
    private static let abbrev = try! NSRegularExpression(
        pattern: #"\b(Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|e\.g|i\.e|a\.m|p\.m|No|Fig|Inc|Ltd|Co)\.$"#,
        options: [.caseInsensitive])
    private static let paraSplit = try! NSRegularExpression(pattern: #"\n\s*\n|\n(?=\s*[-*•\d]+[.)]?\s)"#)
    private static let sentenceSplit = try! NSRegularExpression(
        pattern: #"(?<=[.!?…]["'”’)\]]?)\s+(?=[\p{Lu}\p{N}"'“‘(\[])"#)
    private static let clauseBreak = try! NSRegularExpression(pattern: #"[,;:—–]\s|\s[-—–]\s"#)

    private static func split(_ s: String, _ re: NSRegularExpression) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var cursor = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        return out
    }

    private static func collapseWhitespace(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Split text into sentences for streaming; paragraphs always break.
    public static func sentences(_ text: String, maxChars: Int = 400) -> [String] {
        var result: [String] = []
        let norm = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for para in split(norm, paraSplit) {
            let p = collapseWhitespace(para)
            if p.isEmpty { continue }
            var carry = ""
            for piece in split(p, sentenceSplit) {
                let s = carry.isEmpty ? piece : carry + " " + piece
                if abbrev.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil {
                    carry = s; continue
                }
                carry = ""
                result += splitLong(s, maxChars)
            }
            if !carry.isEmpty { result += splitLong(carry, maxChars) }
        }
        return result
    }

    /// True when the text ends a sentence (so a full sentence pause follows), not a clause.
    public static func endsSentence(_ s: String) -> Bool {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let l = t.last, "\"'”’)]".contains(l) { t.removeLast() }
        guard let last = t.last else { return true }
        return ".!?…".contains(last) || last.isLetter || last.isNumber
    }

    /// Sentences, with a long first sentence cut at its first clause break so the first audio is ready sooner.
    public static func forStreaming(_ text: String, firstMaxChars: Int = 60, minClauseChars: Int = 15) -> [String] {
        var list = sentences(text)
        guard let first = list.first, first.count > firstMaxChars else { return list }
        let ns = first as NSString
        guard let m = clauseBreak.firstMatch(in: first, range: NSRange(location: minClauseChars, length: ns.length - minClauseChars))
        else { return list }
        let cut = m.range.location + m.range.length
        let head = ns.substring(to: cut).trimmingCharacters(in: .whitespaces)
        let tail = ns.substring(from: cut).trimmingCharacters(in: .whitespaces)
        if tail.count < minClauseChars { return list }
        list[0] = head
        list.insert(tail, at: 1)
        return list
    }

    private static func splitLong(_ input: String, _ maxLen: Int) -> [String] {
        var out: [String] = []
        var s = Array(input)
        while s.count > maxLen {
            var cut = lastIndex(of: ";:,", in: s, before: maxLen)
            if cut < maxLen / 3 { cut = lastIndex(of: " ", in: s, before: maxLen) }
            if cut <= 0 { cut = maxLen }
            out.append(String(s[...cut]).trimmingCharacters(in: .whitespaces))
            s = Array(String(s[(cut + 1)...]).trimmingCharacters(in: .whitespaces))
        }
        if !s.isEmpty { out.append(String(s)) }
        return out
    }

    /// Like C# LastIndexOfAny(chars, startIndex): search from startIndex backwards; -1 if none.
    static func lastIndex(of chars: String, in s: [Character], before start: Int) -> Int {
        var i = min(start, s.count - 1)
        while i >= 0 { if chars.contains(s[i]) { return i }; i -= 1 }
        return -1
    }
}
