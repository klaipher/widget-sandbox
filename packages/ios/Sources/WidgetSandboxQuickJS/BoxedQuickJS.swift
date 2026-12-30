// The boxed QuickJS engine: the same fork commit as the native one, compiled to
// wasm and translated back to C (packages/quickjs-box), behind the scalar C
// surface of CQuickJSBox. One box is one runtime and one context in a linear
// memory of its own. No JSValue and no engine pointer reaches this file: host
// functions receive their arguments as bytes inside the box, valid during the
// call, and never call back into it (the box does the conversions that
// hostTrampoline does for the native engine).
//
// "Contain and crash": a fault inside the box ends the process, as an engine
// crash does today (docs/decisions.md, "QuickJS in a wasm2c box"). What this
// class reports as `QuickJSError.engineFault` is only what it can refuse
// without the engine: a box that cannot be created, a call from inside a host
// function.

#if os(macOS) && canImport(CQuickJSBox)
import CQuickJSBox
import Foundation
@_spi(QuickJSEngines) import WidgetSandbox

@safe final class BoxedQuickJS: QuickJSEngine {
    /// False when CQuickJSBox was compiled without optimization: such a box is 11-48 times slower than the native
    /// engine, far past a widget's CPU limits, and is refused.
    static var isOptimized: Bool { qjsbox_build_optimized() }
    /// "guard-pages" or "bounds-checks", and the QuickJS commit the box was built from.
    static var buildMode: String { unsafe String(cString: qjsbox_build_mode()) }
    static var quickJSCommit: String { unsafe String(cString: qjsbox_quickjs_commit()) }

    private var box: OpaquePointer?
    private var functions: [Int32: ([String]) -> HostReturn] = [:]
    private var wordFunctions: [Int32: (Double, Span<Double>, String) -> Void] = [:]
    private var opsFunctions: [Int32: (Span<Int32>, Span<UInt8>) -> Void] = [:]
    private var captured: [String: Int32] = [:]

    // The deadlines live in the box's host layer, in C: the engine's interrupt check runs no Swift.
    var deadline: TimeInterval = .infinity { didSet { unsafe qjsbox_set_deadlines(box, deadline, cpuDeadline) } }
    var cpuDeadline: TimeInterval = .infinity { didSet { unsafe qjsbox_set_deadlines(box, deadline, cpuDeadline) } }
    var interrupted: Bool {
        get { unsafe qjsbox_interrupted(box) }
        set { if !newValue { unsafe qjsbox_clear_interrupted(box) } }
    }

    init(memoryLimitBytes: Int, maxStackBytes: Int) throws {
        var options = qjsbox_options(memory_limit_bytes: max(0, memoryLimitBytes), native_stack_bytes: max(0, maxStackBytes))
        var callbacks = unsafe qjsbox_callbacks(opaque: Unmanaged.passUnretained(self).toOpaque(), call: boxedCall, words: boxedWords, ops: boxedOps)
        var error: UnsafePointer<CChar>?
        guard let box = unsafe qjsbox_new(&options, &callbacks, &error) else {
            throw unsafe QuickJSError.engineFault(error.map { unsafe String(cString: $0) } ?? "the box could not be created")
        }
        unsafe self.box = unsafe box
    }

    deinit {
        // No engine code runs here: the box's memory is released whatever state the engine is in.
        unsafe qjsbox_free(box)
    }

    var memoryUsed: Int { unsafe qjsbox_memory_used(box) }

    /// The limit is the size the box's memory may grow to: this build of QuickJS cannot measure its own blocks.
    func setMemoryLimit(_ bytes: Int) { unsafe qjsbox_set_memory_limit(box, max(0, bytes)) }

    var memoryUsage: [String: Int] {
        var u = [Int64](repeating: 0, count: 11)
        unsafe qjsbox_memory_usage(box, &u)
        let keys = ["malloc", "used", "atoms", "strings", "objects", "properties", "shapes", "functions", "bytecode", "pc2line", "binary"]
        return Dictionary(uniqueKeysWithValues: zip(keys, u.map { Int($0) }))
    }

    func collectGarbage() { unsafe qjsbox_collect_garbage(box) }

    // MARK: host functions

    func registerFunction(_ name: String, _ handler: @escaping ([String]) -> HostReturn) {
        let magic = Int32(clamping: functions.count)
        functions[magic] = handler
        _ = unsafe qjsbox_register(box, name, Int32(clamping: QJSBOX_FN_STRINGS), magic, 2)
    }

    func registerWordsFunction(_ name: String, _ handler: @escaping (Double, Span<Double>, String) -> Void) {
        let magic = Int32(clamping: wordFunctions.count)
        wordFunctions[magic] = handler
        _ = unsafe qjsbox_register(box, name, Int32(clamping: QJSBOX_FN_WORDS), magic, 3)
    }

    func registerOpsFunction(_ name: String, _ handler: @escaping (Span<Int32>, Span<UInt8>) -> Void) {
        let magic = Int32(clamping: opsFunctions.count)
        opsFunctions[magic] = handler
        _ = unsafe qjsbox_register(box, name, Int32(clamping: QJSBOX_FN_OPS), magic, 2)
    }

    fileprivate func dispatch(magic: Int32, args: [String]) -> HostReturn { functions[magic]?(args) ?? .undefined }

    fileprivate func dispatchWords(magic: Int32, number: Double, words: Span<Double>, text: String) {
        wordFunctions[magic]?(number, words, text)
    }

    fileprivate func dispatchOps(magic: Int32, words: Span<Int32>, strings: Span<UInt8>) {
        opsFunctions[magic]?(words, strings)
    }

    // MARK: evaluating and calling

    private static let refused = "a call into the boxed engine was refused (it was made from inside one of its host functions)"

    private func text(_ r: qjsbox_result) -> String {
        guard unsafe Int(r.kind) == QJSBOX_RESULT_STRING, let p = unsafe r.str else { return "unknown error" }
        return unsafe String(decoding: UnsafeRawBufferPointer(start: p, count: r.len), as: UTF8.self)
    }

    /// The value of a call that ended with `status` (QuickJSContext.readResult), or its exception.
    private func take(_ status: Int32, _ r: qjsbox_result) throws -> JSResult {
        switch Int(status) {
        case QJSBOX_VALUE:
            if unsafe Int(r.kind) == QJSBOX_RESULT_STRING, let p = unsafe r.str {
                return unsafe .string(String(decoding: UnsafeRawBufferPointer(start: p, count: r.len), as: UTF8.self))
            }
            if unsafe Int(r.kind) == QJSBOX_RESULT_NUMBER { return unsafe .number(r.num) }
            return .undefined
        case QJSBOX_EXCEPTION:
            throw unsafe QuickJSError.exception(text(r))
        default:
            throw QuickJSError.engineFault(Self.refused)
        }
    }

    func evaluate(_ code: String, filename: String, asModule: Bool) throws -> JSResult {
        var code = code
        var result = unsafe qjsbox_result()
        let status = code.withUTF8 { b in
            unsafe b.withMemoryRebound(to: CChar.self) { unsafe qjsbox_eval(box, $0.baseAddress, $0.count, filename, asModule, &result) }
        }
        return try unsafe take(status, result)
    }

    func evaluateBytecode(_ blob: Data, source: String) throws -> JSResult {
        var source = source
        var result = unsafe qjsbox_result()
        let status = unsafe blob.withUnsafeBytes { b in
            source.withUTF8 { s in
                unsafe s.withMemoryRebound(to: CChar.self) {
                    unsafe qjsbox_eval_bytecode(box, b.bindMemory(to: UInt8.self).baseAddress, blob.count, $0.baseAddress, $0.count, &result)
                }
            }
        }
        return try unsafe take(status, result)
    }

    func compileBytecode(_ code: String, filename: String) throws -> Data {
        var code = code
        var result = unsafe qjsbox_result()
        let status = code.withUTF8 { b in
            unsafe b.withMemoryRebound(to: CChar.self) { unsafe qjsbox_compile(box, $0.baseAddress, $0.count, filename, &result) }
        }
        guard Int(status) == QJSBOX_VALUE, let p = unsafe result.str else {
            if Int(status) == QJSBOX_EXCEPTION { throw unsafe QuickJSError.exception(text(result)) }
            throw QuickJSError.engineFault(Self.refused)
        }
        return unsafe Data(bytes: p, count: result.len)
    }

    func captureGlobalFunction(_ name: String) -> Bool {
        let slot = unsafe qjsbox_capture(box, name)
        guard slot != 0 else { return false }
        if let old = captured[name] { unsafe qjsbox_release(box, old) }
        captured[name] = slot
        return true
    }

    func call(_ name: String, _ args: [String]) throws -> JSResult {
        guard args.count <= Int(QJSBOX_MAX_ARGS) else { throw QuickJSError.engineFault("more than \(QJSBOX_MAX_ARGS) arguments to \(name)") }
        // Every argument's UTF-8 in one buffer, so the pointers stay valid for the call.
        var bytes: [UInt8] = []
        var ranges: [(Int, Int)] = []
        for arg in args {
            let start = bytes.count
            bytes.append(contentsOf: arg.utf8)
            ranges.append((start, bytes.count - start))
        }
        var result = unsafe qjsbox_result()
        let status: Int32 = bytes.withUnsafeBufferPointer { buf in
            unsafe buf.withMemoryRebound(to: CChar.self) { chars in
                let pointers: [UnsafePointer<CChar>?] = unsafe ranges.map { range in unsafe chars.baseAddress.map { unsafe $0 + range.0 } }
                let lengths = ranges.map { $0.1 }
                return unsafe qjsbox_call(box, captured[name] ?? 0, name, Int32(clamping: args.count), pointers, lengths, &result)
            }
        }
        if Int(status) == QJSBOX_NOT_A_FUNCTION { throw QuickJSError.notAFunction(name) }
        return try unsafe take(status, result)
    }

    var hasPendingJob: Bool { unsafe qjsbox_job_pending(box) }

    func executePendingJobs(onError: (QuickJSError) -> Void) {
        for _ in 0..<100 {
            var result = unsafe qjsbox_result()
            let r = unsafe qjsbox_run_job(box, &result)
            if r < 0 { unsafe onError(.exception(text(result))); continue }
            if r == 0 { break }
        }
    }
}

// The three callbacks of the box (qjsbox_callbacks). They run on the engine's thread, inside a call into the box,
// and must not call into it: everything they need arrives as arguments.

/// What hostTrampoline builds for the native engine: strings up to their first NUL, numbers formatted, the rest empty.
private func boxedCall(_ opaque: UnsafeMutableRawPointer?, _ magic: Int32, _ argc: Int32, _ args: UnsafePointer<qjsbox_arg>?, _ ret: OpaquePointer?) {
    guard let opaque = unsafe opaque else { return }
    let engine = unsafe Unmanaged<BoxedQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    var strings: [String] = []
    strings.reserveCapacity(Int(argc))
    for i in 0..<Int(argc) {
        guard let a = unsafe args?[i] else { break }
        if unsafe Int(a.kind) == QJSBOX_ARG_STRING, let p = unsafe a.str {
            let bytes = unsafe UnsafeRawBufferPointer(start: p, count: a.len)
            let end = unsafe bytes.firstIndex(of: 0) ?? bytes.count
            unsafe strings.append(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[..<end]), as: UTF8.self))
        } else if unsafe Int(a.kind) == QJSBOX_ARG_NUMBER {
            let d = unsafe a.num
            strings.append(d == d.rounded() && abs(d) < 1e15 ? String(Int64(saturating: d)) : String(d))
        } else {
            strings.append("")
        }
    }
    switch engine.dispatch(magic: magic, args: strings) {
    case .undefined:
        break
    case .null:
        unsafe qjsbox_return_null(ret)
    case .number(let n):
        unsafe qjsbox_return_number(ret, n)
    case .string(var s):
        // The native engine takes it as a C string: up to the first NUL.
        s.withUTF8 { b in
            let end = unsafe b.firstIndex(of: 0) ?? b.count
            unsafe b.withMemoryRebound(to: CChar.self) { unsafe qjsbox_return_string(ret, $0.baseAddress, end) }
        }
    case .arrayBuffer(let data):
        unsafe data.withUnsafeBytes { unsafe qjsbox_return_bytes(ret, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
    }
}

private func boxedWords(_ opaque: UnsafeMutableRawPointer?, _ magic: Int32, _ number: Double, _ words: UnsafePointer<UInt8>?, _ bytes: Int,
                        _ text: UnsafePointer<CChar>?, _ textLength: Int) {
    guard let opaque = unsafe opaque, let words = unsafe words else { return }
    let engine = unsafe Unmanaged<BoxedQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    let string = unsafe String(decoding: UnsafeRawBufferPointer(start: text, count: textLength), as: UTF8.self)
    let raw = unsafe UnsafeRawPointer(words)
    if Int(bitPattern: raw) % MemoryLayout<Double>.alignment == 0 {
        let view = unsafe UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Double.self), count: bytes / 8)
        unsafe engine.dispatchWords(magic: magic, number: number, words: view.span, text: string)
    } else {
        // A view at an odd offset of its buffer: the handler gets an aligned copy.
        let copy = unsafe [Double](unsafeUninitializedCapacity: bytes / 8) { buffer, count in
            unsafe memcpy(buffer.baseAddress, raw, bytes / 8 * 8)
            count = bytes / 8
        }
        engine.dispatchWords(magic: magic, number: number, words: copy.span, text: string)
    }
}

private func boxedOps(_ opaque: UnsafeMutableRawPointer?, _ magic: Int32, _ words: UnsafePointer<UInt8>?, _ bytes: Int,
                      _ strings: UnsafePointer<CChar>?, _ stringsLength: Int) {
    guard let opaque = unsafe opaque, let words = unsafe words else { return }
    let engine = unsafe Unmanaged<BoxedQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    let text = unsafe UnsafeBufferPointer(start: UnsafeRawPointer(strings)?.assumingMemoryBound(to: UInt8.self), count: strings == nil ? 0 : stringsLength)
    let raw = unsafe UnsafeRawPointer(words)
    if Int(bitPattern: raw) % MemoryLayout<Int32>.alignment == 0 {
        let view = unsafe UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Int32.self), count: bytes / 4)
        unsafe engine.dispatchOps(magic: magic, words: view.span, strings: text.span)
    } else {
        let copy = unsafe [Int32](unsafeUninitializedCapacity: bytes / 4) { buffer, count in
            unsafe memcpy(buffer.baseAddress, raw, bytes / 4 * 4)
            count = bytes / 4
        }
        unsafe engine.dispatchOps(magic: magic, words: copy.span, strings: text.span)
    }
}
#endif
