// State behind a `Mutex`, for what is not `Sendable` by itself (closures, engines, views handed from one thread to
// another): it is reached only inside `withLock`.

import Synchronization

// Sendable: `state` is read and written inside `lock` only.
@_spi(QuickJSEngines) public final class Guarded<State>: @unchecked Sendable {
    private let lock = Mutex<Void>(())
    private var state: State

    public init(_ state: State) { self.state = state }

    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        // The mutex wants a `sending` result; what `body` returns is the caller's to hand on, as with a plain lock.
        try lock.withLock { _ in Handoff(value: try body(&state)) }.value
    }
}

/// A value handed to another thread, which alone uses it from then on (a block given to a queue, a result taken out of
/// a lock).
// Sendable: the giver does not touch the value after it hands it on.
struct Handoff<Value>: @unchecked Sendable {
    let value: Value
}
