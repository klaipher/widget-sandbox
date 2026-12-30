import Foundation
import QuartzCore
import WidgetSandboxProtocol

/// `@unchecked`: its own counts, like the process's, are changed only inside `shared.withLock`.
final class RemoteCallbackBudget: @unchecked Sendable {
    static let maximumBytes = 64 << 20
    static let maximumCount = 1024
    static let maximumRate = 8192
    static let maximumByteRate = 128 << 20
    private struct Shared {
        var retainedBytes = 0
        var retainedCount = 0
        var rateWindow: TimeInterval = 0
        var rateCount = 0
        var rateBytes = 0
    }
    private static let shared = Guarded(Shared())

    static var usage: (bytes: Int, count: Int) {
        shared.withLock { ($0.retainedBytes, $0.retainedCount) }
    }
    private var bytes = 0
    private var count = 0
    private var window: TimeInterval = 0
    private var windowCount = 0
    private var windowBytes = 0
    private var tripped = false

    func take(_ size: Int, now: TimeInterval = CACurrentMediaTime()) -> (allowed: Bool, firstFailure: Bool) {
        Self.shared.withLock { shared in
            guard !tripped else { return (false, false) }
            if now - shared.rateWindow >= 1 {
                shared.rateWindow = now
                shared.rateCount = 0
                shared.rateBytes = 0
            }
            if now - window >= 1 {
                window = now
                windowCount = 0
                windowBytes = 0
            }
            guard size >= 0, size <= Self.maximumBytes - bytes, count < Self.maximumCount,
                  windowCount < Self.maximumRate, size <= Self.maximumByteRate - windowBytes,
                  size <= (256 << 20) - shared.retainedBytes, shared.retainedCount < 8192,
                  shared.rateCount < 32768, size <= (256 << 20) - shared.rateBytes else {
                tripped = true
                return (false, true)
            }
            shared.retainedBytes += size
            shared.retainedCount += 1
            shared.rateCount += 1
            shared.rateBytes += size
            bytes += size
            count += 1
            windowBytes += size
            windowCount += 1
            return (true, false)
        }
    }

    func give(_ size: Int) {
        Self.shared.withLock { shared in
            shared.retainedBytes -= size
            shared.retainedCount -= 1
            bytes -= size
            count -= 1
        }
    }

    private static let contextKey = "WidgetSandbox.remoteCallbackLease"

    final class Lease {
        private let budget: RemoteCallbackBudget
        private let bytes: Int

        init(_ budget: RemoteCallbackBudget, bytes: Int) {
            self.budget = budget
            self.bytes = bytes
        }

        func perform<T>(_ block: () -> T) -> T {
            let context = Thread.current.threadDictionary
            let previous = context[RemoteCallbackBudget.contextKey]
            context[RemoteCallbackBudget.contextKey] = self
            defer { context[RemoteCallbackBudget.contextKey] = previous }
            return block()
        }

        deinit { budget.give(bytes) }
    }

    static func preserving(_ block: @escaping () -> Void) -> () -> Void {
        guard let lease = Thread.current.threadDictionary[contextKey] as? Lease else { return block }
        return { lease.perform(block) }
    }

    static func cost(_ sizes: Int...) -> Int {
        var total = 256
        for size in sizes {
            guard size >= 0, size <= (maximumBytes - total) / 2 else { return maximumBytes + 1 }
            total += size * 2
        }
        return total
    }

    static func canvasCost(_ canvas: [Int: WidgetCanvasBatch]) -> Int {
        guard canvas.count <= 64 else { return maximumBytes + 1 }
        var total = 0
        for batch in canvas.values {
            guard batch.words.count <= maximumBytes / 8, batch.strings.count <= 65536 else { return maximumBytes + 1 }
            let cost = batch.words.count * 8 + batch.strings.count * 32 + 256
            guard cost <= maximumBytes - total else { return maximumBytes + 1 }
            total += cost
            for string in batch.strings {
                let bytes = string.utf8.count
                guard bytes <= maximumBytes - total else { return maximumBytes + 1 }
                total += bytes
            }
        }
        return total
    }
}
