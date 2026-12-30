public import Foundation
import QuartzCore
import Synchronization

public final class WidgetExecutor: Sendable {
    private struct State {
        var queue: DispatchQueue?
        var pacedBlocks: [() -> Void] = []
        var pacedDrainQueued = false
    }
    private let state: Guarded<State>

    public init(queue: DispatchQueue? = nil) {
        state = Guarded(State(queue: queue))
    }

    public var isMain: Bool { current == nil }

    private var current: DispatchQueue? { state.withLock { $0.queue } }

    public var isCurrent: Bool {
        if let queue = current {
            return DispatchQueue.getSpecific(key: WidgetExecutor.key) == ObjectIdentifier(queue)
        }
        return Thread.isMainThread
    }

    private static let key = DispatchSpecificKey<ObjectIdentifier>()

    public static func makeQueue(_ label: String) -> DispatchQueue {
        let queue = DispatchQueue(label: label, qos: .userInitiated)
        queue.setSpecific(key: key, value: ObjectIdentifier(queue))
        return queue
    }

    private static func wrapped(_ block: @escaping () -> Void) -> () -> Void {
        return {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            block()
            CATransaction.commit()
        }
    }

    private static let urgentByQueue = Guarded<[ObjectIdentifier: [(WidgetExecutor, () -> Void)]]>([:])

    private static func runUrgent(_ queue: DispatchQueue) {
        let items = urgentByQueue.withLock { $0.removeValue(forKey: ObjectIdentifier(queue)) } ?? []
        for (executor, block) in items {
            if executor.current === queue {
                block()
            } else {
                executor.async(block)
            }
        }
    }

    private func enqueue(_ queue: DispatchQueue, _ block: @escaping () -> Void, moved: @escaping (@escaping () -> Void) -> Void) {
        // Handed to the executor, which alone runs them.
        let block = Handoff(value: block)
        let moved = Handoff(value: moved)
        queue.async {
            if self.current === queue {
                WidgetExecutor.wrapped {
                    WidgetExecutor.runUrgent(queue)
                    block.value()
                }()
            } else {
                moved.value(block.value)
            }
        }
    }

    public func urgent(_ block: @escaping () -> Void) {
        guard let queue = current else {
            return async(block)
        }
        WidgetExecutor.urgentByQueue.withLock { $0[ObjectIdentifier(queue), default: []].append((self, block)) }
        queue.async {
            WidgetExecutor.wrapped {
                WidgetExecutor.runUrgent(queue)
            }()
        }
    }

    public func paced(_ block: @escaping () -> Void) {
        guard let queue = current else {
            return MainPacer.shared.async(block)
        }
        let start = state.withLock { state in
            state.pacedBlocks.append(block)
            defer { state.pacedDrainQueued = true }
            return !state.pacedDrainQueued
        }
        if start {
            enqueue(queue, { [weak self] in self?.drainPaced() }) { [weak self] _ in DispatchQueue.main.async { self?.drainPaced() } }
        }
    }

    private func drainPaced() {
        let (blocks, moved) = state.withLock { state in
            let blocks = state.pacedBlocks
            state.pacedBlocks.removeAll()
            state.pacedDrainQueued = false
            return (blocks, state.queue == nil)
        }
        if moved {
            blocks.forEach { MainPacer.shared.async($0) }
            return
        }
        for block in blocks {
            if let queue = current {
                WidgetExecutor.runUrgent(queue)
            }
            block()
        }
    }

    public func async(_ block: @escaping () -> Void) {
        if let queue = current {
            enqueue(queue, block) { self.async($0) }
        } else {
            let block = Handoff(value: block)
            DispatchQueue.main.async { block.value() }
        }
    }

    public func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) {
        if let queue = current {
            let block = Handoff(value: block)
            queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.async(block.value)
            }
        } else {
            let block = Handoff(value: block)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { block.value() }
        }
    }

    public static var stayOffMain: Bool {
        get { stayOffMainSetting.load(ordering: .sequentiallyConsistent) }
        set { stayOffMainSetting.store(newValue, ordering: .sequentiallyConsistent) }
    }

    private static let stayOffMainSetting = Atomic<Bool>({
        if let value = ProcessInfo.processInfo.environment["TW_STAY_OFFMAIN"] {
            return value != "0"
        }
        if UserDefaults.standard.object(forKey: "TwidgetOffMain") != nil {
            return UserDefaults.standard.bool(forKey: "TwidgetOffMain")
        }
        return true
    }())

    public func moveToMain(_ completion: @escaping () -> Void) {
        let handed = Handoff(value: completion)
        if WidgetExecutor.stayOffMain, current != nil {
            DispatchQueue.main.async { handed.value() }
            return
        }
        guard let queue = current else {
            if Thread.isMainThread {
                completion()
            } else {
                DispatchQueue.main.async { handed.value() }
            }
            return
        }
        queue.async {
            self.state.withLock { $0.queue = nil }
            DispatchQueue.main.async { handed.value() }
        }
    }
}
