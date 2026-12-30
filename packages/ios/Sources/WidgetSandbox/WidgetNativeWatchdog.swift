public import Foundation
import QuartzCore

public final class WidgetNativeWatchdog: Sendable {
    public static let shared = WidgetNativeWatchdog()
    private struct State {
        var active: [UUID: TimeInterval] = [:]
        var failed = false
    }
    private let state = Guarded(State())
    private let timer: any DispatchSourceTimer
    private let timeout: TimeInterval
    private let expired: @Sendable () -> Void

    public init(timeout: TimeInterval = 8, expired: @escaping @Sendable () -> Void = { _exit(EXIT_FAILURE) }) {
        self.timeout = timeout
        self.expired = expired
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "widget.native.watchdog", qos: .utility))
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
    }

    public func begin() -> () -> Void {
        let id = UUID()
        let overloaded: Bool? = state.withLock { state in
            guard !state.failed else { return nil }
            let overloaded = state.active.count >= 128
            if !overloaded { state.active[id] = CACurrentMediaTime() + timeout }
            return overloaded
        }
        guard let overloaded else { return {} }
        if overloaded { fail() }
        return { [weak self] in
            self?.state.withLock { _ = $0.active.removeValue(forKey: id) }
        }
    }

    private func check() {
        let now = CACurrentMediaTime()
        let timedOut = state.withLock { $0.active.values.contains { $0 <= now } }
        if timedOut { fail() }
    }

    private func fail() {
        let first = state.withLock { state in
            defer { state.failed = true }
            return !state.failed
        }
        if first { expired() }
    }

    deinit { timer.cancel() }
}
