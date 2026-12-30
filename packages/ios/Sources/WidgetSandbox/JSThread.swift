// A QuickJS runtime is pinned to one thread with a known, large stack.
//
// Why not a serial DispatchQueue: GCD runs the queue's blocks on whichever
// pool thread is free (512 KB stack each) and QuickJS measures recursion from
// the stack pointer it saw at creation — later blocks on another thread hit a
// bogus "Maximum call stack size exceeded", and a real deep recursion would
// overrun the small pool stack before QuickJS could report it. The iOS main
// thread (1 MB) is not much better for the validator. So every runtime gets a
// dedicated Thread with `stackSize` bytes, and the QuickJS limit stays well
// under it, which turns any overflow into a catchable RangeError.

public import Foundation
import Synchronization

public final class JSThread: Sendable {
    /// Real stack of the thread; `QuickJSContext.maxStackBytes` must stay below it.
    public static let stackSize = 8 << 20
    /// Safe QuickJS limit for a context that only ever runs on a `JSThread`.
    public static let jsStackLimit = 6 << 20

    // Set once in init; only `start`, `isCurrent` and stack size are used, which Thread allows from any thread.
    private nonisolated(unsafe) let thread: Thread
    private let state = State()

    // Sendable: `shared` is behind its lock, `stopped` is read and written on the thread only.
    private final class State: @unchecked Sendable {
        struct Shared {
            var runLoop: CFRunLoop?
            var early: [() -> Void] = []
            var operationWatchdog: (() -> (() -> Void))?
        }
        let shared = Guarded(Shared())
        /// The thread's own.
        var stopped = false

        func enter() {
            // A port keeps the run loop alive while there is nothing scheduled.
            RunLoop.current.add(Port(), forMode: .default)
            let loop = RunLoop.current.getCFRunLoop()
            shared.withLock { $0.runLoop = loop }
            runEarly()
            if !stopped { CFRunLoopRun() }
        }

        private func runEarly() {
            var queued = shared.withLock { shared in
                defer { shared.early = [] }
                return shared.early
            }
            for i in queued.indices {
                autoreleasepool { queued[i]() }
                queued[i] = {}
            }
        }
    }

    public init(name: String, qos: QualityOfService = .userInitiated) {
        let state = self.state
        unsafe thread = Thread { state.enter() }
        unsafe thread.name = name
        unsafe thread.stackSize = Self.stackSize
        unsafe thread.qualityOfService = qos
        unsafe thread.start()
    }

    public var operationWatchdog: (() -> (() -> Void))? {
        get { state.shared.withLock { $0.operationWatchdog } }
        set { state.shared.withLock { $0.operationWatchdog = newValue } }
    }

    public var isCurrent: Bool { unsafe Thread.current === thread }

    /// Runs `block` on the thread, after everything queued before it.
    public func async(_ block: @escaping () -> Void) {
        let pending: (runLoop: CFRunLoop, block: () -> Void)? = state.shared.withLock { shared in
            let guarded: () -> Void
            if let watchdog = shared.operationWatchdog {
                guarded = {
                    let finish = watchdog()
                    defer { finish() }
                    block()
                }
            } else {
                guarded = block
            }
            guard let runLoop = shared.runLoop else {
                shared.early.append(guarded)
                return nil
            }
            return (runLoop, guarded)
        }
        guard let (runLoop, guarded) = pending else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, guarded)
        CFRunLoopWakeUp(runLoop)
    }

    /// Runs `block` on the thread and waits for it (inline when already there).
    /// `block` is escaping because CFRunLoop releases a performed block only
    /// after it returns — later than our semaphore fires — so a non-escaping
    /// wrapper (`withoutActuallyEscaping`) trips the runtime check at random.
    public func sync<T>(_ block: @escaping () -> T) -> T {
        if isCurrent { return block() }
        let done = DispatchSemaphore(value: 0)
        let result = Guarded<T?>(nil)
        async { let value = block(); result.withLock { $0 = value }; done.signal() }
        while true {
            done.wait()
            // The block stores its value before the signal; it never runs anywhere but on the thread.
            if let value = result.withLock({ $0 }) { return value }
        }
    }

    /// `@unchecked`: `cancelled` is atomic; the timer is the thread's, and the owner is set before the handle is handed out.
    public final class Scheduled: @unchecked Sendable {
        fileprivate let cancelled = Atomic<Bool>(false)
        fileprivate weak var timer: Timer?
        fileprivate weak var owner: JSThread?
        /// Safe from any thread; the block will not run after this returns.
        public func cancel() {
            cancelled.store(true, ordering: .sequentiallyConsistent)
            guard let owner else { return }
            if owner.isCurrent {
                timer?.invalidate()
            } else {
                owner.async { [weak self] in self?.timer?.invalidate() }
            }
        }
    }

    /// Runs `block` on the thread after `delay` seconds unless cancelled.
    public func after(_ delay: TimeInterval, _ block: @escaping () -> Void) -> Scheduled {
        let handle = Scheduled()
        handle.owner = self
        async { [state] in
            if handle.cancelled.load(ordering: .sequentiallyConsistent) { return }
            let watchdog = state.shared.withLock { $0.operationWatchdog }
            let action: () -> Void
            if let watchdog = watchdog {
                action = {
                    let finish = watchdog()
                    defer { finish() }
                    block()
                }
            } else {
                action = block
            }
            // Runs on this thread's run loop, where it was made.
            nonisolated(unsafe) let run = action
            let t = Timer(timeInterval: max(0, delay), repeats: false) { _ in
                if !handle.cancelled.load(ordering: .sequentiallyConsistent) { unsafe run() }
            }
            handle.timer = t
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), t, CFRunLoopMode.defaultMode)
        }
        return handle
    }

    /// Stops the run loop once queued work has run; the thread then exits.
    public func stop() {
        async { [state] in
            state.stopped = true
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }
}
