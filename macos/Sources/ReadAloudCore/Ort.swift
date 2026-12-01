import COnnxRuntime
import Foundation

/// Where ONNX Runtime runs the model.
public enum Backend: String, CaseIterable, Codable, Sendable {
    /// ONNX Runtime CPU execution provider (default: fastest and most reliable in the benchmark).
    case cpu
    /// ONNX Runtime Core ML execution provider (Neural Engine + GPU + CPU). Kept as an option;
    /// see macos/bench/RESULTS.md for why it is not the default.
    case coreml

    public var label: String { self == .cpu ? "CPU" : "Core ML" }
}

public enum ORTInfo {
    public static var version: String { Ort.version }
}

public struct OrtError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { "ONNX Runtime: \(message)" }
}

/// Thin wrapper over the ONNX Runtime C API (only what ReadAloud needs).
final class Ort {
    static let api: UnsafePointer<OrtApi> = {
        guard let base = OrtGetApiBase(), let api = base.pointee.GetApi(UInt32(ORT_API_VERSION)) else {
            fatalError("ONNX Runtime C API version \(ORT_API_VERSION) not available")
        }
        return api
    }()

    static let env: OpaquePointer = {
        var env: OpaquePointer?
        try! check(api.pointee.CreateEnv(ORT_LOGGING_LEVEL_ERROR, "readaloud", &env))
        return env!
    }()

    static func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        let msg = String(cString: api.pointee.GetErrorMessage(status)!)
        api.pointee.ReleaseStatus(status)
        throw OrtError(message: msg)
    }

    /// Kokoro runs fastest with one intra-op thread per performance core (4 on an M4); using the
    /// efficiency cores too is ~20% slower. READALOUD_ORT_THREADS overrides (0 = ONNX Runtime default).
    static let performanceCores: Int = {
        var n: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) == 0, n > 0 { return Int(n) }
        return max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    }()

    static var version: String { String(cString: OrtGetApiBase().pointee.GetVersionString()!) }
}

/// One ONNX model session with float/int64 tensor inputs and a single float output.
final class OrtSession {
    private let session: OpaquePointer
    private let memInfo: OpaquePointer
    let inputNames: [String]
    let outputNames: [String]
    let backend: Backend

    init(modelPath: String, backend: Backend, threads: Int = 0) throws {
        let api = Ort.api.pointee
        var so: OpaquePointer?
        try Ort.check(api.CreateSessionOptions(&so))
        defer { api.ReleaseSessionOptions(so) }
        try Ort.check(api.SetSessionGraphOptimizationLevel(so, ORT_ENABLE_ALL))
        let env = Int(ProcessInfo.processInfo.environment["READALOUD_ORT_THREADS"] ?? "") ?? -1
        let n = threads > 0 ? threads : (env >= 0 ? env : Ort.performanceCores)
        if n > 0 { try Ort.check(api.SetIntraOpNumThreads(so, Int32(n))) }
        if backend == .coreml {
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ReadAloud/coreml", isDirectory: true)
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let opts: [(String, String)] = [
                ("ModelFormat", "MLProgram"),
                ("MLComputeUnits", "ALL"),
                ("RequireStaticInputShapes", "0"),
                ("ModelCacheDirectory", cache.path),
            ]
            try withCStrings(opts.map(\.0)) { keys in
                try withCStrings(opts.map(\.1)) { vals in
                    try Ort.check(api.SessionOptionsAppendExecutionProvider(so, "CoreML", keys, vals, opts.count))
                }
            }
        }
        var s: OpaquePointer?
        try Ort.check(api.CreateSession(Ort.env, modelPath, so, &s))
        session = s!
        self.backend = backend

        var alloc: UnsafeMutablePointer<OrtAllocator>?
        try Ort.check(api.GetAllocatorWithDefaultOptions(&alloc))
        func names(count: (OpaquePointer?, UnsafeMutablePointer<Int>?) -> OpaquePointer?,
                   name: (OpaquePointer?, Int, UnsafeMutablePointer<OrtAllocator>?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> OpaquePointer?) throws -> [String] {
            var n = 0
            try Ort.check(count(s, &n))
            return try (0..<n).map { i in
                var p: UnsafeMutablePointer<CChar>?
                try Ort.check(name(s, i, alloc, &p))
                defer { _ = api.AllocatorFree(alloc, p) }
                return String(cString: p!)
            }
        }
        inputNames = try names(count: { api.SessionGetInputCount($0, $1) },
                               name: { api.SessionGetInputName($0, $1, $2, $3) })
        outputNames = try names(count: { api.SessionGetOutputCount($0, $1) },
                                name: { api.SessionGetOutputName($0, $1, $2, $3) })
        var mi: OpaquePointer?
        try Ort.check(api.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &mi))
        memInfo = mi!
    }

    deinit {
        Ort.api.pointee.ReleaseMemoryInfo(memInfo)
        Ort.api.pointee.ReleaseSession(session)
    }

    enum Input {
        case int64([Int64], [Int64])   // data, shape
        case float([Float], [Int64])
    }

    /// Run with named inputs; returns the first output as floats.
    func run(_ inputs: [(String, Input)]) throws -> [Float] {
        let api = Ort.api.pointee
        // Keep the backing buffers alive until Run returns.
        var buffers: [UnsafeMutableRawPointer] = []
        var values: [OpaquePointer?] = []
        defer {
            for v in values { api.ReleaseValue(v) }
            for b in buffers { b.deallocate() }
        }
        for (_, input) in inputs {
            var value: OpaquePointer?
            switch input {
            case let .int64(data, shape):
                let bytes = data.count * MemoryLayout<Int64>.stride
                let buf = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 8), alignment: 8)
                buffers.append(buf)
                data.withUnsafeBytes { buf.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                try shape.withUnsafeBufferPointer { sp in
                    try Ort.check(api.CreateTensorWithDataAsOrtValue(memInfo, buf, bytes, sp.baseAddress, shape.count,
                                                                     ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &value))
                }
            case let .float(data, shape):
                let bytes = data.count * MemoryLayout<Float>.stride
                let buf = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 4), alignment: 8)
                buffers.append(buf)
                data.withUnsafeBytes { buf.copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                try shape.withUnsafeBufferPointer { sp in
                    try Ort.check(api.CreateTensorWithDataAsOrtValue(memInfo, buf, bytes, sp.baseAddress, shape.count,
                                                                     ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &value))
                }
            }
            values.append(value)
        }
        var output: OpaquePointer?
        try withCStrings(inputs.map(\.0)) { inNames in
            try withCStrings([outputNames[0]]) { outNames in
                try values.withUnsafeBufferPointer { vp in
                    try Ort.check(api.Run(session, nil, inNames, vp.baseAddress, inputs.count, outNames, 1, &output))
                }
            }
        }
        defer { api.ReleaseValue(output) }
        var info: OpaquePointer?
        try Ort.check(api.GetTensorTypeAndShape(output, &info))
        defer { api.ReleaseTensorTypeAndShapeInfo(info) }
        var count = 0
        try Ort.check(api.GetTensorShapeElementCount(info, &count))
        var raw: UnsafeMutableRawPointer?
        try Ort.check(api.GetTensorMutableData(output, &raw))
        guard let raw, count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Float.self), count: count))
    }
}

/// Calls body with a C array of C strings that live for the duration of the call.
func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) throws -> R) rethrows -> R {
    let ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    defer { ptrs.forEach { free($0) } }
    let constPtrs = ptrs.map { UnsafePointer($0) }
    return try constPtrs.withUnsafeBufferPointer { try body($0.baseAddress!) }
}
