// The native QuickJS engine: a thin Swift wrapper over quickjs-ng (through
// CQuickJS/qjs_shim). One runtime, one context, string-based host functions.
// All methods must be called from the thread/queue that owns the context.
// `QuickJSContext` (WidgetSandbox) runs it for `.native` once this target is
// linked (QuickJSEngines.swift registers it).

import CQuickJS
import Foundation
@_spi(QuickJSEngines) import WidgetSandbox

@safe final class NativeQuickJS: QuickJSEngine {
    let runtime: OpaquePointer
    let context: OpaquePointer
    private var functions: [Int32: ([String]) -> HostReturn] = [:]

    /// Interrupt deadline in `ProcessInfo.systemUptime` seconds; `.infinity` disables it.
    public var deadline: TimeInterval = .infinity
    /// Interrupt deadline in CPU seconds of the thread running JS (`threadCPUTime`); `.infinity` disables it.
    public var cpuDeadline: TimeInterval = .infinity

    /// Set by the interrupt handler when the deadline fired; reset by the caller.
    public internal(set) var interrupted = false

    /// `maxStackBytes` must stay below the real stack of whichever thread enters JS
    /// (GCD pool threads: 512 KB; iOS main thread: 1 MB; JSThread: 8 MB). QuickJS
    /// only *detects* overflow against this limit; the OS kills the process at the
    /// real one. A debug build of quickjs-ng needs ~10 KB of C stack per JS call.
    public init(memoryLimitBytes: Int, maxStackBytes: Int = 384 << 10) {
        unsafe runtime = unsafe JS_NewRuntime()
        unsafe JS_SetMaxStackSize(runtime, maxStackBytes)
        // The limit applies once the context exists: a limit too small for the
        // context itself must fail the first evaluation, not the initializer.
        unsafe context = unsafe JS_NewContext(runtime)
        unsafe JS_SetMemoryLimit(runtime, memoryLimitBytes)
        let opaque = unsafe Unmanaged.passUnretained(self).toOpaque()
        unsafe JS_SetContextOpaque(context, opaque)
        // No module loader is installed: `import()` of anything fails inside the sandbox.
        unsafe JS_SetInterruptHandler(runtime, { _, opaque in
            guard let opaque = unsafe opaque else { return 0 }
            let ctx = unsafe Unmanaged<NativeQuickJS>.fromOpaque(opaque).takeUnretainedValue()
            if ProcessInfo.processInfo.systemUptime > ctx.deadline || (ctx.cpuDeadline != .infinity && QuickJSContext.threadCPUTime() > ctx.cpuDeadline) {
                ctx.interrupted = true
                return 1
            }
            return 0
        }, unsafe opaque)
    }

    private var captured: [String: JSValue] = unsafe [:]

    deinit {
        for unsafe value in unsafe captured.values { unsafe qjs_free_value(context, value) }
        unsafe JS_FreeContext(context)
        unsafe JS_FreeRuntime(runtime)
    }

    public var memoryUsed: Int { unsafe qjs_memory_used(runtime) }

    /// A prewarmed runtime adopts the limit of the host that takes it.
    public func setMemoryLimit(_ bytes: Int) { unsafe JS_SetMemoryLimit(runtime, bytes) }

    /// `JS_ComputeMemoryUsage` in bytes, for diagnostics and memory tests.
    public var memoryUsage: [String: Int] {
        var u = JSMemoryUsage()
        unsafe JS_ComputeMemoryUsage(runtime, &u)
        return ["malloc": Int(u.malloc_size), "used": Int(u.memory_used_size), "atoms": Int(u.atom_size), "strings": Int(u.str_size), "objects": Int(u.obj_size), "properties": Int(u.prop_size), "shapes": Int(u.shape_size), "functions": Int(u.js_func_size), "bytecode": Int(u.js_func_code_size), "pc2line": Int(u.js_func_pc2line_size), "binary": Int(u.binary_object_size)]
    }

    public func collectGarbage() { unsafe JS_RunGC(runtime) }

    // MARK: host functions

    /// Exposes `name(...)` to the sandbox. Arguments arrive as strings (numbers are formatted).
    public func registerFunction(_ name: String, _ handler: @escaping ([String]) -> HostReturn) {
        let magic = Int32(clamping: functions.count)
        functions[magic] = handler
        let fn = unsafe qjs_new_cfunction_magic(context, hostTrampoline, name, 2, magic)
        _ = unsafe qjs_set_global_prop(context, name, fn) // takes ownership of fn
    }

    fileprivate func dispatch(magic: Int32, args: [String]) -> HostReturn {
        functions[magic]?(args) ?? .undefined
    }

    fileprivate func toJS(_ value: HostReturn) -> JSValue {
        switch value {
        case .undefined: return unsafe qjs_undefined()
        case .null: return unsafe qjs_null()
        case .string(let s): return s.withCString { unsafe qjs_new_string(context, $0) }
        case .number(let n): return unsafe qjs_new_float64(context, n)
        case .arrayBuffer(let data):
            return unsafe data.withUnsafeBytes { buf in
                unsafe qjs_new_array_buffer_copy(context, buf.bindMemory(to: UInt8.self).baseAddress, data.count)
            }
        }
    }

    // MARK: evaluating and calling

    /// QuickJS measures stack depth from the stack pointer it saw when the runtime
    /// was created; re-read it on every entry so a call from another thread (or
    /// from a different depth of the same one) is measured against the right stack.
    /// Contexts in the product are pinned to a JSThread anyway — this is the belt.
    private func enterJS() { unsafe JS_UpdateStackTop(runtime) }

    private func takeException() -> QuickJSError {
        guard let c = unsafe qjs_take_exception_description(context) else { return .exception("unknown error") }
        defer { unsafe free(c) }
        return unsafe .exception(String(cString: c))
    }

    private func readResult(_ v: JSValue) -> JSResult {
        defer { unsafe qjs_free_value(context, v) }
        if unsafe qjs_is_string(v) {
            var length = 0
            guard let c = unsafe JS_ToCStringLen2(context, &length, v, false) else { return .undefined }
            defer { unsafe JS_FreeCString(context, c) }
            return unsafe .string(String(decoding: UnsafeRawBufferPointer(start: c, count: length), as: UTF8.self))
        }
        if unsafe qjs_is_number(v) { return unsafe .number(qjs_to_float64(context, v)) }
        return .undefined
    }

    @discardableResult
    public func evaluate(_ code: String, filename: String, asModule: Bool) throws -> JSResult {
        enterJS()
        var bytes = Array(code.utf8)
        bytes.append(0)
        let evaluated = bytes.withUnsafeBufferPointer { buf in
            unsafe buf.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buf.count) { ptr in
                unsafe qjs_eval(context, ptr, buf.count - 1, filename, asModule)
            }
        }
        guard let v = unsafe evaluated else { throw QuickJSError.engineFault("there is no source to run") }
        if unsafe qjs_is_exception(v) { throw takeException() }
        return unsafe readResult(v)
    }

    /// Runs one of our own precompiled bundles (`.qbc`, see qjs_shim.h), checked
    /// against the source it was built from; throws on any mismatch so the caller
    /// can fall back to `evaluate`. Never for widget code: bytecode is not verified.
    @discardableResult
    public func evaluateBytecode(_ blob: Data, source: String) throws -> JSResult {
        enterJS()
        var source = source
        let v = unsafe blob.withUnsafeBytes { b in
            source.withUTF8 { s in
                unsafe qjs_eval_bytecode(context, b.bindMemory(to: UInt8.self).baseAddress, blob.count, s.withMemoryRebound(to: CChar.self) { $0.baseAddress }, s.count)
            }
        }
        if unsafe qjs_is_exception(v) { throw takeException() }
        return unsafe readResult(v)
    }

    /// Compiles `code` into the same container the build ships (tests).
    public func compileBytecode(_ code: String, filename: String) throws -> Data {
        enterJS()
        // JS_Eval reads input[len], which must be NUL; String.withUTF8 does not promise a terminator.
        var bytes = Array(code.utf8)
        bytes.append(0)
        var len = 0
        let blob = bytes.withUnsafeBufferPointer { buf in
            unsafe buf.baseAddress?.withMemoryRebound(to: CChar.self, capacity: buf.count) { unsafe qjs_compile_bytecode(context, $0, buf.count - 1, filename, &len) } ?? nil
        }
        guard let blob = unsafe blob else { throw takeException() }
        defer { unsafe qjs_free_bytecode(context, blob) }
        return unsafe Data(bytes: blob, count: len)
    }

    private var wordFunctions: [Int32: (Double, Span<Double>, String) -> Void] = [:]

    /// `name(number, words: Float64Array, text)`: the words are only valid during the call.
    public func registerWordsFunction(_ name: String, _ handler: @escaping (Double, Span<Double>, String) -> Void) {
        let magic = Int32(clamping: wordFunctions.count)
        wordFunctions[magic] = handler
        let fn = unsafe qjs_new_cfunction_magic(context, wordsTrampoline, name, 3, magic)
        _ = unsafe qjs_set_global_prop(context, name, fn)
    }

    private var opsFunctions: [Int32: (Span<Int32>, Span<UInt8>) -> Void] = [:]

    /// `name(words: Int32Array, strings: string)`: the words and the string's UTF-8 are only valid during the call.
    public func registerOpsFunction(_ name: String, _ handler: @escaping (Span<Int32>, Span<UInt8>) -> Void) {
        let magic = Int32(clamping: opsFunctions.count)
        opsFunctions[magic] = handler
        let fn = unsafe qjs_new_cfunction_magic(context, opsTrampoline, name, 2, magic)
        _ = unsafe qjs_set_global_prop(context, name, fn)
    }

    fileprivate func dispatchOps(magic: Int32, words: Span<Int32>, strings: Span<UInt8>) {
        opsFunctions[magic]?(words, strings)
    }

    fileprivate func dispatchWords(magic: Int32, number: Double, words: Span<Double>, text: String) {
        wordFunctions[magic]?(number, words, text)
    }

    /// Keeps a private reference to the global function `name`, which `call(name)` uses from then on even after the global is deleted.
    @discardableResult
    public func captureGlobalFunction(_ name: String) -> Bool {
        enterJS()
        let fn = unsafe qjs_get_global_prop(context, name)
        guard unsafe qjs_is_function(context, fn) else {
            unsafe qjs_free_value(context, fn)
            return false
        }
        if let old = unsafe captured[name] { unsafe qjs_free_value(context, old) }
        unsafe captured[name] = unsafe fn
        return true
    }

    /// Calls the global function `name` with string arguments.
    @discardableResult
    public func call(_ name: String, _ args: [String]) throws -> JSResult {
        enterJS()
        let own = unsafe captured[name] == nil
        let fn = unsafe captured[name] ?? qjs_get_global_prop(context, name)
        defer { if own { unsafe qjs_free_value(context, fn) } }
        guard unsafe qjs_is_function(context, fn) else { throw QuickJSError.notAFunction(name) }
        var argv = unsafe args.map { arg -> JSValue in
            var arg = arg
            return arg.withUTF8 { b in unsafe b.withMemoryRebound(to: CChar.self) { unsafe qjs_new_string_len(context, $0.baseAddress, $0.count) } }
        }
        defer { for unsafe v in unsafe argv { unsafe qjs_free_value(context, v) } }
        let r = argv.withUnsafeMutableBufferPointer { buf in unsafe qjs_call(context, fn, Int32(clamping: buf.count), buf.baseAddress) }
        if unsafe qjs_is_exception(r) { throw takeException() }
        return unsafe readResult(r)
    }

    var nativeContext: OpaquePointer? { unsafe context }

    private var sideChannelFunctions: [Int32: ([Widget3DArgument]) -> HostReturn] = [:]

    /// `name(op, ...)` for a side channel (Widget3DChannel): numbers, the op string (at most 32 bytes, first argument
    /// only) and typed arrays borrowed for the call; at most `Widget3DChannel.maxArguments` arguments.
    func registerSideChannelFunction(_ name: String, _ handler: @escaping ([Widget3DArgument]) -> HostReturn) -> Bool {
        let magic = Int32(clamping: sideChannelFunctions.count)
        sideChannelFunctions[magic] = handler
        let fn = unsafe qjs_new_cfunction_magic(context, sideChannelTrampoline, name, 8, magic)
        _ = unsafe qjs_set_global_prop(context, name, fn)
        return true
    }

    fileprivate func dispatchSideChannel(magic: Int32, args: [Widget3DArgument]) -> HostReturn {
        sideChannelFunctions[magic]?(args) ?? .undefined
    }

    public var hasPendingJob: Bool { unsafe qjs_is_job_pending(runtime) }

    /// Runs queued promise jobs. Errors thrown by jobs are reported through `onError` and do not stop the loop.
    public func executePendingJobs(onError: (QuickJSError) -> Void) {
        enterJS()
        for _ in 0..<100 {
            var ctx: OpaquePointer? = nil
            let r = unsafe qjs_execute_pending_job(runtime, &ctx)
            if r < 0 { onError(takeException()); continue }
            if r == 0 { break }
        }
    }
}

/// Single C trampoline for every registered host function; `magic` selects the Swift closure.
private func hostTrampoline(_ ctxPtr: OpaquePointer?, _ this: JSValue, _ argc: Int32, _ argv: UnsafeMutablePointer<JSValue>?, _ magic: Int32) -> JSValue {
    guard let ctxPtr = unsafe ctxPtr, let opaque = unsafe JS_GetContextOpaque(ctxPtr) else { return unsafe qjs_undefined() }
    let ctx = unsafe Unmanaged<NativeQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    var args: [String] = []
    args.reserveCapacity(Int(argc))
    for i in 0..<Int(argc) {
        guard let v = unsafe argv?[i] else { break }
        if unsafe qjs_is_string(v), let c = unsafe qjs_to_cstring(ctxPtr, v) {
            unsafe args.append(String(cString: c))
            unsafe qjs_free_cstring(ctxPtr, c)
        } else if unsafe qjs_is_number(v) {
            let d = unsafe qjs_to_float64(ctxPtr, v)
            args.append(d == d.rounded() && abs(d) < 1e15 ? String(Int64(saturating: d)) : String(d))
        } else {
            args.append("")
        }
    }
    return unsafe ctx.toJS(ctx.dispatch(magic: magic, args: args))
}

private func wordsTrampoline(_ ctxPtr: OpaquePointer?, _ this: JSValue, _ argc: Int32, _ argv: UnsafeMutablePointer<JSValue>?, _ magic: Int32) -> JSValue {
    guard let ctxPtr = unsafe ctxPtr, let opaque = unsafe JS_GetContextOpaque(ctxPtr), argc >= 3, let argv = unsafe argv else { return unsafe qjs_undefined() }
    let ctx = unsafe Unmanaged<NativeQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    guard unsafe qjs_is_number(argv[0]), unsafe qjs_is_string(argv[2]) else { return unsafe qjs_undefined() }
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0
    guard unsafe qjs_typed_array_bytes(ctxPtr, argv[1], &pointer, &length) == Int32(clamping: JS_TYPED_ARRAY_FLOAT64.rawValue), let pointer = unsafe pointer, length % 8 == 0 else { return unsafe qjs_undefined() }
    var count = 0
    guard let c = unsafe JS_ToCStringLen2(ctxPtr, &count, argv[2], false) else { return unsafe qjs_undefined() }
    let text = unsafe String(decoding: UnsafeRawBufferPointer(start: c, count: count), as: UTF8.self)
    unsafe JS_FreeCString(ctxPtr, c)
    let number = unsafe qjs_to_float64(ctxPtr, argv[0])
    let words = unsafe UnsafeRawPointer(pointer).bindMemory(to: Double.self, capacity: length / 8)
    let view = unsafe UnsafeBufferPointer(start: words, count: length / 8)
    unsafe ctx.dispatchWords(magic: magic, number: number, words: view.span, text: text)
    return unsafe qjs_undefined()
}

private func opsTrampoline(_ ctxPtr: OpaquePointer?, _ this: JSValue, _ argc: Int32, _ argv: UnsafeMutablePointer<JSValue>?, _ magic: Int32) -> JSValue {
    guard let ctxPtr = unsafe ctxPtr, let opaque = unsafe JS_GetContextOpaque(ctxPtr), argc >= 2, let argv = unsafe argv, unsafe qjs_is_string(argv[1]) else { return unsafe qjs_undefined() }
    let ctx = unsafe Unmanaged<NativeQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0
    guard unsafe qjs_typed_array_bytes(ctxPtr, argv[0], &pointer, &length) == Int32(clamping: JS_TYPED_ARRAY_INT32.rawValue), let pointer = unsafe pointer, length % 4 == 0 else { return unsafe qjs_undefined() }
    var count = 0
    guard let c = unsafe JS_ToCStringLen2(ctxPtr, &count, argv[1], false) else { return unsafe qjs_undefined() }
    defer { unsafe JS_FreeCString(ctxPtr, c) }
    let words = unsafe UnsafeRawPointer(pointer).bindMemory(to: Int32.self, capacity: length / 4)
    let bytes = unsafe UnsafeRawPointer(c).bindMemory(to: UInt8.self, capacity: count)
    let wordView = unsafe UnsafeBufferPointer(start: words, count: length / 4)
    let byteView = unsafe UnsafeBufferPointer(start: bytes, count: count)
    unsafe ctx.dispatchOps(magic: magic, words: wordView.span, strings: byteView.span)
    return unsafe qjs_undefined()
}

private func sideChannelTrampoline(_ ctx: OpaquePointer?, _ this: JSValue, _ argc: Int32, _ argv: UnsafeMutablePointer<JSValue>?, _ magic: Int32) -> JSValue {
    guard let ctx = unsafe ctx, let argv = unsafe argv, argc > 0, Int(argc) <= Widget3DChannel.maxArguments, let opaque = unsafe JS_GetContextOpaque(ctx) else {
        return unsafe qjs_undefined()
    }
    let engine = unsafe Unmanaged<NativeQuickJS>.fromOpaque(opaque).takeUnretainedValue()
    var args: [Widget3DArgument] = []
    args.reserveCapacity(Int(argc))
    for i in 0 ..< Int(argc) {
        let value = unsafe argv[i]
        if unsafe qjs_is_number(value) {
            unsafe args.append(.number(qjs_to_float64(ctx, value)))
        } else if unsafe qjs_is_string(value) {
            if i == 0, let c = unsafe qjs_to_cstring(ctx, value) {
                let op = unsafe String(cString: c)
                unsafe qjs_free_cstring(ctx, c)
                args.append(op.utf8.count <= 32 ? .string(op) : .none)
            } else {
                args.append(.none)
            }
        } else {
            var pointer: UnsafeMutablePointer<UInt8>?
            var length = 0
            let type = unsafe qjs_typed_array_bytes(ctx, value, &pointer, &length)
            if type >= 0, let pointer = unsafe pointer {
                let kind: Widget3DBytes.Kind = type == Int32(clamping: JS_TYPED_ARRAY_FLOAT32.rawValue) ? .float32 : type == Int32(clamping: JS_TYPED_ARRAY_UINT16.rawValue) ? .uint16 : type == Int32(clamping: JS_TYPED_ARRAY_UINT32.rawValue) ? .uint32 : .other
                unsafe args.append(.bytes(Widget3DBytes(borrowedPointer: UnsafeRawPointer(pointer), length: length, kind: kind)))
            } else {
                if type < 0, let pending = unsafe qjs_take_exception_description(ctx) { unsafe free(pending) }
                args.append(.none)
            }
        }
    }
    switch engine.dispatchSideChannel(magic: magic, args: args) {
    case .number(let n):
        return unsafe qjs_new_float64(ctx, n)
    case .string(let s):
        return s.withCString { unsafe qjs_new_string(ctx, $0) }
    default:
        return unsafe qjs_undefined()
    }
}
