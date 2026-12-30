public import Foundation
import CoreGraphics
import QuartzCore

/// `@unchecked`: everything that changes is behind `state`; `host` runs on its executor until the one `adopt` takes it.
public final class WidgetPrepared: @unchecked Sendable {
    public let host: WidgetHost
    public let width: CGFloat
    public let theme: WidgetTheme
    public let startedAt: CFTimeInterval
    private struct State {
        var signaled = false
        var height: CGFloat = 0
        var ready = false
        var readyAt: CFTimeInterval?
        var adopted = false
        var onReady: ((WidgetPrepared) -> Void)?
    }
    private let state = Guarded(State())
    private let done = DispatchSemaphore(value: 0)

    init(host: WidgetHost, width: CGFloat, theme: WidgetTheme) {
        self.host = host
        self.width = width
        self.theme = theme
        self.startedAt = CACurrentMediaTime()
    }

    public var height: CGFloat { state.withLock { $0.height } }

    public var isReady: Bool { state.withLock { $0.ready } }

    public var readyLatency: CFTimeInterval? { state.withLock { $0.readyAt }.map { $0 - startedAt } }

    /// Called once on the main thread when the widget reached its first laid-out content (immediately if it already has).
    public var onReady: ((WidgetPrepared) -> Void)? {
        get { state.withLock { $0.onReady } }
        set {
            let fire = state.withLock { state in
                state.onReady = newValue
                return state.ready && newValue != nil
            }
            if let newValue = newValue, fire {
                let callback = Handoff(value: newValue)
                DispatchQueue.main.async {
                    callback.value(self)
                }
            }
        }
    }

    func update(_ diagnostics: WidgetDiagnostics) {
        let signal = state.withLock { state in
            if diagnostics.height > 0 {
                state.height = diagnostics.height
            }
            let ready = !state.ready && ((diagnostics.rendered && diagnostics.firstContentMs != nil) || diagnostics.dead != nil)
            if ready {
                state.ready = true
                state.readyAt = CACurrentMediaTime()
            }
            let signal = ready && !state.signaled
            if signal {
                state.signaled = true
            }
            return signal
        }
        if signal {
            done.signal()
            if let onReady = onReady {
                let callback = Handoff(value: onReady)
                DispatchQueue.main.async {
                    callback.value(self)
                }
            }
        }
    }

    @discardableResult
    public func wait(timeout: TimeInterval) -> Bool {
        if isReady {
            return true
        }
        if timeout <= 0 {
            return false
        }
        if done.wait(timeout: .now() + timeout) == .success {
            done.signal()
            return true
        }
        return false
    }

    public func adopt() -> WidgetHost? {
        let first = state.withLock { state in
            defer { state.adopted = true }
            return !state.adopted
        }
        return first ? host : nil
    }

    public var isAdopted: Bool { state.withLock { $0.adopted } }

    public func discard() {
        if adopt() != nil {
            host.destroy()
        }
        WidgetPreparer.forget(self)
    }
}

public enum WidgetPreparer {
    private struct State {
        var queueCount = 2
        var outstandingLimit = 16
        var shellWait: TimeInterval = 0.01
        var queues: [DispatchQueue] = []
        var next = 0
        var outstanding: [ObjectIdentifier: WidgetPrepared] = [:]
        var order: [ObjectIdentifier] = []
        var started = 0
        var evicted = 0

        mutating func nextQueue() -> DispatchQueue {
            if queues.isEmpty {
                queues = (0..<max(1, queueCount)).map { WidgetExecutor.makeQueue("widget.prepare.\($0)") }
            }
            let queue = queues[next % queues.count]
            next += 1
            return queue
        }
    }
    private static let state = Guarded(State())

    public static var queueCount: Int {
        get { state.withLock { $0.queueCount } }
        set { state.withLock { $0.queueCount = newValue } }
    }
    public static var outstandingLimit: Int {
        get { state.withLock { $0.outstandingLimit } }
        set { state.withLock { $0.outstandingLimit = newValue } }
    }
    public static var shellWait: TimeInterval {
        get { state.withLock { $0.shellWait } }
        set { state.withLock { $0.shellWait = newValue } }
    }
    public static var started: Int { state.withLock { $0.started } }
    public static var evicted: Int { state.withLock { $0.evicted } }

    static func sharedQueue() -> DispatchQueue {
        state.withLock { $0.nextQueue() }
    }

    public static func prepare(html: String, theme: WidgetTheme, width: CGFloat, options: WidgetHost.Options, tracked: Bool = true) -> WidgetPrepared? {
        guard let shell = WidgetShellPool.shared.take(width: width, wait: shellWait) else {
            return nil
        }
        let queue = state.withLock { state in
            state.started += 1
            return state.nextQueue()
        }
        let executor = WidgetExecutor(queue: queue)
        var options = options
        options.visible = false
        var made: WidgetHost?
        queue.sync {
            CATransaction.begin()
            defer { CATransaction.commit() }
            made = try? WidgetHost(html: html, theme: theme, width: width, options: options, executor: executor, shell: shell)
        }
        guard let host = made else {
            return nil
        }
        let prepared = WidgetPrepared(host: host, width: width, theme: theme)
        let handed = Handoff(value: host)
        queue.async { [prepared, handed] in
            handed.value.onChangeOnExecutor = { [weak prepared] diagnostics in
                prepared?.update(diagnostics)
            }
            prepared.update(handed.value.diagnostics)
        }
        if !tracked {
            return prepared
        }
        let victims = state.withLock { state in
            var victims: [WidgetPrepared] = []
            let key = ObjectIdentifier(prepared)
            state.outstanding[key] = prepared
            state.order.append(key)
            while state.order.count > state.outstandingLimit {
                let old = state.order.removeFirst()
                if let victim = state.outstanding.removeValue(forKey: old) {
                    victims.append(victim)
                    state.evicted += 1
                }
            }
            return victims
        }
        victims.forEach { $0.discard() }
        return prepared
    }

    static func forget(_ prepared: WidgetPrepared) {
        state.withLock { state in
            let key = ObjectIdentifier(prepared)
            if state.outstanding.removeValue(forKey: key) != nil {
                state.order.removeAll { $0 == key }
            }
        }
    }

    public static func adopted(_ prepared: WidgetPrepared) {
        forget(prepared)
    }

    public static var outstandingCount: Int { state.withLock { $0.outstanding.count } }
}
