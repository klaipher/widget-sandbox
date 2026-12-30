public import Foundation
import CoreGraphics
import QuartzCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Renderer views made ahead on the main thread, so a widget prepared on a
/// background queue never creates a view there. A shell is an empty renderer
/// (no document, no script) inside its container; it is used once.
public final class WidgetShellPool: Sendable {
    public static let shared = WidgetShellPool()

    public struct Shell {
        let container: WidgetContainerView
        let renderer: any Renderer
    }

    private struct State {
        var factory: ((CGFloat) -> any Renderer)?
        var targetSize = 6
        var made = 0, taken = 0, misses = 0
        var shells: [CGFloat: [Shell]] = [:]
        var wantedWidth: CGFloat?
        var refillScheduled = false
    }
    private let state = Guarded(State())

    /// Builds the empty renderer for a shell (main thread); nil disables the pool.
    public var factory: ((CGFloat) -> any Renderer)? {
        get { state.withLock { $0.factory } }
        set { state.withLock { $0.factory = newValue } }
    }
    public var targetSize: Int {
        get { state.withLock { $0.targetSize } }
        set { state.withLock { $0.targetSize = newValue } }
    }
    public var made: Int { state.withLock { $0.made } }
    public var taken: Int { state.withLock { $0.taken } }
    public var misses: Int { state.withLock { $0.misses } }

    static func makeContainer(_ renderer: any Renderer, width: CGFloat) -> WidgetContainerView {
        // Views are made on the main thread only, which `assumeIsolated` checks.
        nonisolated(unsafe) let renderer = renderer
        return MainActor.assumeIsolated {
            let container = WidgetContainerView(frame: CGRect(x: 0, y: 0, width: width, height: 300))
            unsafe renderer.view.frame = container.bounds
            #if canImport(UIKit)
            unsafe renderer.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.clipsToBounds = true
            #else
            unsafe renderer.view.autoresizingMask = [.width, .height]
            container.wantsLayer = true
            container.layer?.masksToBounds = true
            #endif
            unsafe container.addSubview(renderer.view)
            return container
        }
    }

    public var count: Int {
        state.withLock { $0.shells.values.reduce(0) { $0 + $1.count } }
    }

    /// A shell of this width, waiting up to `wait` for the main thread to make one.
    public func take(width: CGFloat, wait: TimeInterval) -> Shell? {
        let deadline = CACurrentMediaTime() + wait
        while true {
            if let shell = take(width: width) {
                return shell
            }
            if Thread.isMainThread || CACurrentMediaTime() >= deadline {
                return nil
            }
            usleep(500)
        }
    }

    private func take(width: CGFloat) -> Shell? {
        guard factory != nil else {
            return nil
        }
        let shell: Shell? = state.withLock { state in
            let shell = state.shells[width]?.popLast()
            if shell != nil {
                state.taken += 1
            } else {
                state.misses += 1
            }
            state.wantedWidth = width
            return shell
        }
        scheduleRefill()
        return shell
    }

    public func available(width: CGFloat) -> Bool {
        state.withLock { state in
            state.wantedWidth = state.wantedWidth ?? width
            return !(state.shells[width]?.isEmpty ?? true)
        }
    }

    public func prewarm(width: CGFloat) {
        state.withLock { $0.wantedWidth = width }
        scheduleRefill()
    }

    private func scheduleRefill() {
        let schedule = state.withLock { state in
            defer { state.refillScheduled = true }
            return !state.refillScheduled
        }
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            self?.refillOne()
        }
    }

    private func refillOne() {
        let wanted: (width: CGFloat, factory: (CGFloat) -> any Renderer, have: Int)? = state.withLock { state in
            state.refillScheduled = false
            guard let width = state.wantedWidth, let factory = state.factory else {
                return nil
            }
            return (width, factory, state.shells[width]?.count ?? 0)
        }
        guard let (width, factory, have) = wanted, have < targetSize else {
            return
        }
        let t0 = CACurrentMediaTime()
        let renderer = factory(width)
        let shell = Shell(container: WidgetShellPool.makeContainer(renderer, width: width), renderer: renderer)
        WidgetWarmup.mainThreadWork?("shell-create", (CACurrentMediaTime() - t0) * 1000)
        state.withLock { state in
            state.shells[width, default: []].append(shell)
            state.made += 1
            for key in state.shells.keys where key != width {
                state.shells[key] = nil
            }
        }
        if have + 1 < targetSize {
            scheduleRefill()
        }
    }

    public func drain() {
        state.withLock { $0.shells.removeAll() }
    }
}
