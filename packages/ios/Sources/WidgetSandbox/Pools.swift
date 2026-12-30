// Pre-warmed sandbox parts for hosts that come and go quickly (a scrolling
// chat): engines whose runtime already evaluated the sandbox bundle, and
// validators (one trusted QuickJS context each, all on the shared validator
// thread) that are recycled with a fresh instance when a host is destroyed.
// Renderers have their own pool next to the WebKit environment
// (`RendererPool`); `WidgetWarmup` fills all three. Main thread only.
//
// An engine is never recycled: once widget code ran in a runtime, the runtime
// dies with the widget. A validator never ran untrusted code, so recycling it
// is `__twValidator.create()` again in the same context.

public import Foundation
import QuartzCore

public final class EnginePool: Sendable {
    public static let shared = EnginePool()

    private struct State {
        var targetSize = 0
        var resources: SandboxResources = .shared
        var created = 0, taken = 0, hits = 0
        var features: Set<String> = []
        var backend: QuickJSBackend = .default
        var idle: [SandboxEngine] = []
        var refillScheduled = false
    }
    private let state = Guarded(State())

    /// Engines to keep prewarmed; 0 disables the pool.
    public var targetSize: Int {
        get { state.withLock { $0.targetSize } }
        set {
            state.withLock { $0.targetSize = newValue }
            refill()
        }
    }
    public var resources: SandboxResources {
        get { state.withLock { $0.resources } }
        set { state.withLock { $0.resources = newValue } }
    }
    public var created: Int { state.withLock { $0.created } }
    public var taken: Int { state.withLock { $0.taken } }
    public var hits: Int { state.withLock { $0.hits } }
    /// Features new engines are prewarmed with (`SandboxEngine.runtimeFeatures`); set it to what the hosts advertise. Main thread.
    public var features: Set<String> {
        get { state.withLock { $0.features } }
        set {
            let changed = state.withLock { state in
                defer { state.features = newValue }
                return state.features != newValue
            }
            guard changed else { return }
            drain()
            refill()
        }
    }
    /// The build of QuickJS new engines are prewarmed on (`SandboxEngine.backend`); set it to what the hosts ask for. Main thread.
    public var backend: QuickJSBackend {
        get { state.withLock { $0.backend } }
        set {
            let changed = state.withLock { state in
                defer { state.backend = newValue }
                return state.backend != newValue
            }
            guard changed else { return }
            drain()
            refill()
        }
    }

    public var count: Int { state.withLock { $0.idle.count } }

    public func prewarm(_ n: Int) {
        targetSize = max(targetSize, n)
        refill()
    }

    /// A prewarmed engine (its bundle evaluation may still be running on its own thread), or nil when empty.
    /// Only an engine built with exactly `features` is handed out; anything else would silently lose or gain host functions.
    /// The same for `backend`: a host that asked for the boxed engine never gets a native one from the pool.
    public func take(features: Set<String> = [], backend: QuickJSBackend = .default) -> SandboxEngine? {
        let e: SandboxEngine? = state.withLock { state in
            state.taken += 1
            let e = features == state.features && backend == state.backend ? state.idle.popLast() : nil
            if e != nil { state.hits += 1 }
            return e
        }
        scheduleRefill()
        return e
    }

    private func scheduleRefill() {
        let schedule = state.withLock { state in
            if state.refillScheduled || state.idle.count >= state.targetSize { return false }
            state.refillScheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            state.withLock { $0.refillScheduled = false }
            refill()
        }
    }

    private func refill() {
        while count < targetSize {
            let t0 = CACurrentMediaTime()
            let e = SandboxEngine.make(resources: resources, features: features, backend: backend)
            e.prewarm()
            state.withLock { state in
                state.idle.append(e)
                state.created += 1
            }
            WidgetWarmup.mainThreadWork?("engine-create", (CACurrentMediaTime() - t0) * 1000)
        }
    }

    public func drain() {
        let engines = state.withLock { state in
            defer { state.idle.removeAll() }
            return state.idle
        }
        engines.forEach { $0.terminate() }
    }
}

public final class ValidatorPool: Sendable {
    public static let shared = ValidatorPool()

    private struct State {
        var targetSize = 0
        var resources: SandboxResources = .shared
        var created = 0, taken = 0, hits = 0, recycled = 0
        var idle: [any WidgetValidator] = []
        var refillScheduled = false
    }
    private let state = Guarded(State())

    public var targetSize: Int {
        get { state.withLock { $0.targetSize } }
        set {
            state.withLock { $0.targetSize = newValue }
            refill()
        }
    }
    public var resources: SandboxResources {
        get { state.withLock { $0.resources } }
        set { state.withLock { $0.resources = newValue } }
    }
    public var created: Int { state.withLock { $0.created } }
    public var taken: Int { state.withLock { $0.taken } }
    public var hits: Int { state.withLock { $0.hits } }
    public var recycled: Int { state.withLock { $0.recycled } }

    public var count: Int { state.withLock { $0.idle.count } }

    public func prewarm(_ n: Int) {
        targetSize = max(targetSize, n)
        refill()
    }

    public func take(theme: String) -> any WidgetValidator? {
        let taken: any WidgetValidator? = state.withLock { state in
            state.taken += 1
            state.idle.removeAll { !$0.isAlive }
            let taken = state.idle.popLast()
            if taken != nil { state.hits += 1 }
            return taken
        }
        guard let v = taken else { scheduleRefill(); return nil }
        if theme != "light" { v.perform { v.reset(theme: theme) } }
        scheduleRefill()
        return v
    }

    private func scheduleRefill() {
        let schedule = state.withLock { state in
            if state.refillScheduled || state.idle.count >= state.targetSize { return false }
            state.refillScheduled = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            state.withLock { $0.refillScheduled = false }
            refill()
        }
    }

    /// Back into the pool with a fresh instance (the previous widget's node model
    /// is gone): cheaper than a new context, so the pool holds up to twice its
    /// target of recycled validators.
    public func recycle(_ validator: any WidgetValidator) {
        guard validator.isAlive, count < max(targetSize * 2, 1) else { return }
        validator.perform { [self] in
            validator.onDiag = { _, _ in }
            validator.reset(theme: "light")
            state.withLock { state in
                state.idle.append(validator)
                state.recycled += 1
            }
        }
    }

    /// New contexts are built on the shared validator thread; the main thread never waits for the bundle.
    private func refill() {
        while count < targetSize {
            let t0 = CACurrentMediaTime()
            let made = WidgetValidators.make(theme: "light", resources: resources, shared: true, onDiag: { _, _ in })
            state.withLock { state in
                state.idle.append(made)
                state.created += 1
            }
            WidgetWarmup.mainThreadWork?("validator-create", (CACurrentMediaTime() - t0) * 1000)
        }
    }

    public func drain() { state.withLock { $0.idle.removeAll() } }
}

/// Everything a chat screen prewarms before the first bubble: the WebKit
/// environment (rule list, web content process), renderer documents, engines
/// with the sandbox bundle evaluated, validator contexts.
public enum WidgetWarmup {
    /// Main-thread work the pools do (name, ms): a profiler hook for the demo's hitch hunt.
    public static var mainThreadWork: ((String, Double) -> Void)? {
        get { mainThreadHook.withLock { $0 } }
        set { mainThreadHook.withLock { $0 = newValue } }
    }
    private static let mainThreadHook = Guarded<((String, Double) -> Void)?>(nil)

    public static func prewarm(renderers: Int, engines: Int, validators: Int, width: CGFloat = 360, parkingView: PlatformView? = nil) {
        _ = SandboxResources.shared
        if WidgetValidators.factory == nil { _ = TrustedValidator.sharedThreadForNextValidator() }
        // Main thread only (this type's header), which `assumeIsolated` checks.
        if renderers > 0 { MainActor.assumeIsolated { RendererEnvironment.shared.prewarm() } }
        unsafe RendererPool.shared.width = width
        if let parkingView { unsafe RendererPool.shared.parkingView = parkingView }
        unsafe RendererPool.shared.prewarm(renderers)
        EnginePool.shared.prewarm(engines)
        ValidatorPool.shared.prewarm(validators)
    }

    /// One line for a diagnostics panel.
    public static var status: String {
        let ruleList = MainActor.assumeIsolated { RendererEnvironment.shared.ruleListSource }
        return unsafe "pools: renderers \(RendererPool.shared.count)/\(RendererPool.shared.targetSize) (hits \(RendererPool.shared.hits)/\(RendererPool.shared.taken)), engines \(EnginePool.shared.count)/\(EnginePool.shared.targetSize) (hits \(EnginePool.shared.hits)/\(EnginePool.shared.taken)), validators \(ValidatorPool.shared.count)/\(ValidatorPool.shared.targetSize) (hits \(ValidatorPool.shared.hits)/\(ValidatorPool.shared.taken), recycled \(ValidatorPool.shared.recycled)), rule list \(ruleList)"
    }
}
