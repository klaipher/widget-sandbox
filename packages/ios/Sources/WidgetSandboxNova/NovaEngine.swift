// The Nova engine (packages/nova-engine): a JavaScript engine written in Rust
// with `#![forbid(unsafe_code)]`, behind the C interface of its nova_embed_ffi
// crate (nova_engine.h), the only place with `unsafe`. No engine pointer or
// value reaches this file: scripts and arguments go in as UTF-8 copies, and a
// host function receives copies of its arguments (strings, numbers, the bytes
// of typed arrays), valid during the call, and never calls back into the
// engine (the library refuses such a call).
//
// Nova runs the sandbox bundle from source: the `.qbc` files are QuickJS
// bytecode. A panic inside the engine is caught by the library and makes the
// engine dead; every later call fails with `QuickJSError.engineFault`.

#if os(macOS) && canImport(NovaEngineFFI)
import Foundation
import NovaEngineFFI
@_spi(QuickJSEngines) import WidgetSandbox

/// Our own bundles compiled once per process (`nova_script_compile`) and evaluated by every Nova engine
/// (`nova_engine_eval_script`): an engine then skips parsing and compiling about 600 KB of JavaScript, which was most of
/// its boot. A compiled script holds no engine state, is never freed, and cannot be made from bytes; only bundles of
/// the package come here, never widget code. A bundle the engine cannot share, or that does not compile, is
/// evaluated from its source, which also reports the error.
final class NovaCompiledBundles: Sendable {
    static let shared = NovaCompiledBundles()

    @safe private struct Entry {
        let source: String
        let script: OpaquePointer?
    }

    private let entries = Guarded<[String: [Entry]]>([:])

    /// The compiled script of `source`, compiling it the first time (other engines wait meanwhile rather than compile
    /// it too); nil when it cannot be shared or does not compile. Every distinct source is compiled once and kept.
    func script(for source: String, filename: String) -> OpaquePointer? {
        unsafe entries.withLock { entries in
            if let entry = entries[filename]?.first(where: { $0.source == source }) {
                return unsafe entry.script
            }
            var text = source
            var error = unsafe nova_result()
            let script = text.withUTF8 { unsafe nova_script_compile($0.baseAddress, $0.count, &error) }
            unsafe nova_result_free(&error)
            unsafe entries[filename, default: []].append(Entry(source: source, script: script))
            return unsafe script
        }
    }

    /// For the tests: how many bundles compiled to shared code.
    var compiledCount: Int {
        entries.withLock { $0.values.joined().filter { unsafe $0.script != nil }.count }
    }
}

@safe final class NovaEngine: QuickJSEngine {
    /// "nova_embed <version> (nova <commit>)".
    static var version: String { unsafe String(cString: nova_embed_version()) }

    /// Whether this build of the library enforces the interrupt (CPU deadlines), the memory limit and the stack guard
    /// (`nova_embed_limits`). An engine is never created without all three: a script that never ends would never be
    /// stopped, and runaway recursion would overflow the thread's stack.
    static var enforcesLimits: Bool {
        let all = UInt32(clamping: NOVA_LIMIT_INTERRUPT) | UInt32(clamping: NOVA_LIMIT_HEAP) | UInt32(clamping: NOVA_LIMIT_STACK)
        return nova_embed_limits() & all == all
    }

    /// The native stack Nova's JavaScript may use on a thread whose QuickJS limit is `maxStackBytes`: three quarters
    /// of it, so the frames between two of the engine's checks and the host's own stay inside the thread's stack.
    static func stackLimit(maxStackBytes: Int) -> Int { max(0, maxStackBytes) / 4 * 3 }

    /// The bytes Nova may allocate for a context whose QuickJS limit is `memoryLimitBytes`. Nova counts every byte its
    /// allocations hold (nova_engine.h), and with our bundle evaluated and nothing of a widget's yet it holds about
    /// 3 MB more than QuickJS does (4.9 MB against 2.3 MB on arm64 macOS; what a widget then adds costs about the same on
    /// both). The limit is for what a widget builds, so Nova gets that difference on top, as the desktop core's Nova
    /// engine does; no limit stays no limit.
    static func memoryLimit(memoryLimitBytes: Int) -> Int {
        let bundleOverheadBytes = 3 << 20
        return memoryLimitBytes <= 0 ? 0 : memoryLimitBytes + bundleOverheadBytes
    }

    private enum Handler {
        case strings(([String]) -> HostReturn)
        case words((Double, Span<Double>, String) -> Void)
        case ops((Span<Int32>, Span<UInt8>) -> Void)
    }

    private var engine: OpaquePointer?
    private var handlers: [Handler] = []

    // Read by the interrupt callback, which the engine polls every 4096 instructions, inside a call on this thread.
    var deadline: TimeInterval = .infinity
    var cpuDeadline: TimeInterval = .infinity
    var interrupted = false

    init(memoryLimitBytes: Int, maxStackBytes: Int) throws {
        guard Self.enforcesLimits else {
            throw QuickJSError.engineFault("this build of the Nova engine does not enforce its limits (\(nova_embed_limits()) of 7)")
        }
        var error = unsafe nova_result()
        let opaque = unsafe Unmanaged.passUnretained(self).toOpaque()
        guard let engine = unsafe nova_engine_new(Self.memoryLimit(memoryLimitBytes: memoryLimitBytes), Self.stackLimit(maxStackBytes: maxStackBytes), novaHostCall, novaInterrupt, opaque, &error) else {
            defer { unsafe nova_result_free(&error) }
            throw unsafe QuickJSError.engineFault(Self.text(error).isEmpty ? "the Nova engine could not be created" : Self.text(error))
        }
        unsafe nova_result_free(&error)
        unsafe nova_engine_set_time_zone(engine, novaTimeZoneOffset)
        unsafe self.engine = unsafe engine
    }

    deinit {
        unsafe nova_engine_free(engine)
    }

    var memoryUsed: Int { unsafe nova_engine_memory_used(engine) }

    func setMemoryLimit(_ bytes: Int) { _ = unsafe nova_engine_set_memory_limit(engine, Self.memoryLimit(memoryLimitBytes: bytes)) }

    var memoryUsage: [String: Int] {
        let used = memoryUsed
        return ["malloc": used, "used": used]
    }

    func collectGarbage() { _ = unsafe nova_engine_collect_garbage(engine) }

    // MARK: host functions

    private func register(_ name: String, length: UInt32, mode: Int32, _ handler: Handler) {
        let id = UInt32(clamping: handlers.count)
        handlers.append(handler)
        var name = name
        var result = unsafe nova_result()
        _ = name.withUTF8 { unsafe nova_engine_register(engine, $0.baseAddress, $0.count, id, length, mode, &result) }
        unsafe nova_result_free(&result)
    }

    func registerFunction(_ name: String, _ handler: @escaping ([String]) -> HostReturn) {
        register(name, length: 2, mode: Int32(clamping: NOVA_ARGS_VALUES), .strings(handler))
    }

    func registerWordsFunction(_ name: String, _ handler: @escaping (Double, Span<Double>, String) -> Void) {
        register(name, length: 3, mode: Int32(clamping: NOVA_ARGS_VALUES_AND_BYTES), .words(handler))
    }

    func registerOpsFunction(_ name: String, _ handler: @escaping (Span<Int32>, Span<UInt8>) -> Void) {
        register(name, length: 2, mode: Int32(clamping: NOVA_ARGS_VALUES_AND_BYTES), .ops(handler))
    }

    /// What hostTrampoline builds for the native engine: strings up to their first NUL, numbers formatted, the rest
    /// empty; the words and ops functions take the arguments the native trampolines accept and ignore anything else.
    fileprivate func dispatch(id: UInt32, args: UnsafeBufferPointer<nova_arg>, ret: OpaquePointer?) {
        guard Int(id) < handlers.count else { return }
        switch handlers[Int(id)] {
        case .strings(let handler):
            unsafe Self.give(handler(args.map(unsafe Self.string)), to: unsafe ret)
        case .words(let handler):
            guard args.count >= 3, unsafe Int(args[0].kind) == NOVA_VALUE_NUMBER, unsafe Int(args[2].kind) == NOVA_VALUE_STRING,
                  unsafe Int(args[1].kind) == NOVA_VALUE_BYTES, unsafe Int(args[1].array_kind) == NOVA_ARRAY_FLOAT64, unsafe args[1].len % 8 == 0 else { return }
            let text = unsafe Self.utf8(args[2])
            unsafe Self.withAligned(args[1], of: Double.self) { unsafe handler(args[0].number, $0, text) }
        case .ops(let handler):
            guard args.count >= 2, unsafe Int(args[1].kind) == NOVA_VALUE_STRING,
                  unsafe Int(args[0].kind) == NOVA_VALUE_BYTES, unsafe Int(args[0].array_kind) == NOVA_ARRAY_INT32, unsafe args[0].len % 4 == 0 else { return }
            let strings = unsafe UnsafeBufferPointer(start: args[1].bytes, count: args[1].bytes == nil ? 0 : args[1].len)
            unsafe Self.withAligned(args[0], of: Int32.self) { unsafe handler($0, strings.span) }
        }
    }

    private static func utf8(_ arg: nova_arg) -> String {
        guard let bytes = unsafe arg.bytes else { return "" }
        return unsafe String(decoding: UnsafeBufferPointer(start: bytes, count: arg.len), as: UTF8.self)
    }

    private static func string(_ arg: nova_arg) -> String {
        switch unsafe Int(arg.kind) {
        case NOVA_VALUE_STRING:
            guard let bytes = unsafe arg.bytes else { return "" }
            let buffer = unsafe UnsafeBufferPointer(start: bytes, count: arg.len)
            let end = unsafe buffer.firstIndex(of: 0) ?? buffer.count
            return unsafe String(decoding: UnsafeBufferPointer(rebasing: buffer[..<end]), as: UTF8.self)
        case NOVA_VALUE_NUMBER:
            let d = unsafe arg.number
            return d == d.rounded() && abs(d) < 1e15 ? String(Int64(saturating: d)) : String(d)
        default:
            return ""
        }
    }

    /// The argument's bytes as `T`s: in place when aligned, else an aligned copy.
    private static func withAligned<T: BitwiseCopyable>(_ arg: nova_arg, of: T.Type, _ body: (Span<T>) -> Void) {
        let count = unsafe arg.len / MemoryLayout<T>.stride
        guard let bytes = unsafe arg.bytes, count > 0 else {
            body(Span<T>())
            return
        }
        let raw = unsafe UnsafeRawPointer(bytes)
        if Int(bitPattern: raw) % MemoryLayout<T>.alignment == 0 {
            let view = unsafe UnsafeBufferPointer(start: raw.assumingMemoryBound(to: T.self), count: count)
            unsafe body(view.span)
        } else {
            let copy = unsafe [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                unsafe UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(start: raw, count: count * MemoryLayout<T>.stride))
                initialized = count
            }
            body(copy.span)
        }
    }

    private static func give(_ value: HostReturn, to ret: OpaquePointer?) {
        switch value {
        case .undefined:
            break
        case .null:
            unsafe nova_return_null(ret)
        case .number(let n):
            unsafe nova_return_number(ret, n)
        case .string(var s):
            // The native engine takes it as a C string: up to the first NUL.
            s.withUTF8 { b in
                let end = unsafe b.firstIndex(of: 0) ?? b.count
                unsafe nova_return_string(ret, b.baseAddress, end)
            }
        case .arrayBuffer(let data):
            unsafe data.withUnsafeBytes { unsafe nova_return_bytes(ret, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
        }
    }

    // MARK: evaluating and calling

    private static func text(_ r: nova_result) -> String {
        guard let p = unsafe r.bytes else { return "" }
        return unsafe String(decoding: UnsafeBufferPointer(start: p, count: r.len), as: UTF8.self)
    }

    private func error(_ status: Int32, _ r: nova_result) -> QuickJSError {
        let text = unsafe Self.text(r)
        switch Int(status) {
        case NOVA_EXCEPTION: return .exception(text.isEmpty ? "unknown error" : text)
        case NOVA_NOT_A_FUNCTION: return .notAFunction(text)
        case NOVA_INTERRUPTED: return .exception("InternalError: interrupted")
        case NOVA_OUT_OF_MEMORY: return .exception("InternalError: out of memory")
        default: return .engineFault(text.isEmpty ? "the Nova engine failed (status \(status))" : text)
        }
    }

    private func take(_ status: Int32, _ r: inout nova_result) throws -> JSResult {
        defer { unsafe nova_result_free(&r) }
        guard Int(status) == NOVA_OK else { throw unsafe error(status, r) }
        switch unsafe Int(r.kind) {
        case NOVA_VALUE_STRING: return unsafe .string(Self.text(r))
        case NOVA_VALUE_NUMBER: return unsafe .number(r.number)
        default: return .undefined
        }
    }

    func evaluate(_ code: String, filename: String, asModule: Bool) throws -> JSResult {
        var code = code
        var result = unsafe nova_result()
        let status = code.withUTF8 { unsafe nova_engine_eval(engine, $0.baseAddress, $0.count, asModule, &result) }
        return try unsafe take(status, &result)
    }

    func evaluateBundle(_ source: String, filename: String) throws -> Bool {
        guard let script = unsafe NovaCompiledBundles.shared.script(for: source, filename: filename) else {
            _ = try evaluate(source, filename: filename, asModule: false)
            return false
        }
        var result = unsafe nova_result()
        let status = unsafe nova_engine_eval_script(engine, script, &result)
        _ = try unsafe take(status, &result)
        return true
    }

    func evaluateBytecode(_ blob: Data, source: String) throws -> JSResult {
        throw QuickJSError.exception("the Nova engine does not run QuickJS bytecode")
    }

    func compileBytecode(_ code: String, filename: String) throws -> Data {
        throw QuickJSError.exception("the Nova engine does not compile QuickJS bytecode")
    }

    func captureGlobalFunction(_ name: String) -> Bool {
        var name = name
        var captured = false
        var result = unsafe nova_result()
        let status = name.withUTF8 { unsafe nova_engine_capture(engine, $0.baseAddress, $0.count, &captured, &result) }
        unsafe nova_result_free(&result)
        return Int(status) == NOVA_OK && captured
    }

    func call(_ name: String, _ args: [String]) throws -> JSResult {
        guard args.count <= Int(NOVA_MAX_CALL_ARGS) else { throw QuickJSError.engineFault("more than \(NOVA_MAX_CALL_ARGS) arguments to \(name)") }
        // Every argument's UTF-8 in one buffer, so the pointers stay valid for the call.
        var bytes: [UInt8] = []
        var ranges: [(Int, Int)] = []
        for arg in args {
            let start = bytes.count
            bytes.append(contentsOf: arg.utf8)
            ranges.append((start, bytes.count - start))
        }
        var name = name
        var result = unsafe nova_result()
        let status: Int32 = bytes.withUnsafeBufferPointer { buf in
            let strs = unsafe ranges.map { range in unsafe nova_str(ptr: range.1 == 0 ? nil : buf.baseAddress.map { unsafe $0 + range.0 }, len: range.1) }
            return strs.withUnsafeBufferPointer { argv in
                name.withUTF8 { unsafe nova_engine_call(engine, $0.baseAddress, $0.count, argv.baseAddress, argv.count, &result) }
            }
        }
        return try unsafe take(status, &result)
    }

    var hasPendingJob: Bool { unsafe nova_engine_has_pending_job(engine) }

    func executePendingJobs(onError: (QuickJSError) -> Void) {
        for _ in 0..<100 {
            var ran = false
            var result = unsafe nova_result()
            let status = unsafe nova_engine_run_job(engine, &ran, &result)
            if !ran {
                unsafe nova_result_free(&result)
                break
            }
            if Int(status) != NOVA_OK {
                let failure = unsafe error(status, result)
                unsafe nova_result_free(&result)
                onError(failure)
                if case .engineFault = failure { break }
                continue
            }
            unsafe nova_result_free(&result)
        }
    }
}

// The two callbacks of the library. They run on the engine's thread, inside a call into it, and must not call into
// it: everything they need arrives as arguments.

private func novaHostCall(_ opaque: UnsafeMutableRawPointer?, _ id: UInt32, _ args: UnsafePointer<nova_arg>?, _ argc: Int, _ ret: OpaquePointer?) {
    guard let opaque = unsafe opaque else { return }
    let engine = unsafe Unmanaged<NovaEngine>.fromOpaque(opaque).takeUnretainedValue()
    unsafe engine.dispatch(id: id, args: UnsafeBufferPointer(start: args, count: args == nil ? 0 : argc), ret: ret)
}

/// Seconds east of UTC at that instant in the user's time zone, daylight saving time included: what QuickJS reads from
/// localtime_r, and the box from its `tz_offset` import.
private func novaTimeZoneOffset(_ opaque: UnsafeMutableRawPointer?, _ unixSeconds: Int64) -> Int32 {
    Int32(clamping: TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(unixSeconds))))
}

private func novaInterrupt(_ opaque: UnsafeMutableRawPointer?) -> Bool {
    guard let opaque = unsafe opaque else { return false }
    let engine = unsafe Unmanaged<NovaEngine>.fromOpaque(opaque).takeUnretainedValue()
    if ProcessInfo.processInfo.systemUptime > engine.deadline
        || (engine.cpuDeadline != .infinity && QuickJSContext.threadCPUTime() > engine.cpuDeadline) {
        engine.interrupted = true
        return true
    }
    return false
}
#endif
