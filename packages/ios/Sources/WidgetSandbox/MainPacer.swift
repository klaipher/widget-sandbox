import Foundation
import QuartzCore

/// Main-thread delivery for hosts that validate off the main thread: blocks run
/// in the order they were queued, at most `budget` seconds of them per main run
/// loop turn, so a burst of renderer work from many widgets cannot hold the main
/// thread for a whole frame.
/// `@unchecked`: the queue is behind `state`; `budget` is read and set on the main thread.
final class MainPacer: @unchecked Sendable {
    static let shared = MainPacer()

    var budget: CFTimeInterval = 0.004
    private struct State {
        var queue: [() -> Void] = []
        var head = 0
        var scheduled = false
    }
    private let state = Guarded(State())

    func async(_ block: @escaping () -> Void) {
        let schedule = state.withLock { state in
            state.queue.append(block)
            defer { state.scheduled = true }
            return !state.scheduled
        }
        if schedule {
            DispatchQueue.main.async { self.drain() }
        }
    }

    private func drain() {
        let start = CACurrentMediaTime()
        while true {
            let next: (() -> Void)? = state.withLock { state in
                if state.head == state.queue.count {
                    state.queue.removeAll(keepingCapacity: true)
                    state.head = 0
                    state.scheduled = false
                    return nil
                }
                let block = state.queue[state.head]
                state.queue[state.head] = {}
                state.head += 1
                return block
            }
            guard let block = next else { return }
            block()
            if CACurrentMediaTime() - start > budget { break }
        }
        let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in self?.drain() }
        RunLoop.main.add(timer, forMode: .common)
    }
}
