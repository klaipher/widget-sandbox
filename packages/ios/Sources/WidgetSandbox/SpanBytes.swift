// Byte reading for the parsers of what a widget sent: they walk a `Span`, so every index is checked in release builds
// too. The C searches and conversions that take pointers are here only, each inside the span's own bounds.

import Foundation

extension String {
    /// The string's UTF-8 as a span, made contiguous first where it is a bridged one.
    @inline(__always) func withSpan<R>(_ body: (Span<UInt8>) throws -> R) rethrows -> R {
        var text = self
        text.makeContiguousUTF8()
        // Through `withUTF8` rather than `utf8.span`: measured faster for the short names the validator checks, and the
        // body still sees only the checked span.
        return try text.withUTF8 { try body(unsafe $0.span) }
    }

    /// `String(decoding:as: UTF8.self)` of a span.
    @inline(__always) init(utf8 bytes: Span<UInt8>) {
        self = bytes.withUnsafeBufferPointer { unsafe String(decoding: $0, as: UTF8.self) }
    }
}

extension Array where Element == UInt8 {
    @inline(__always) mutating func append(_ bytes: Span<UInt8>) {
        bytes.withUnsafeBufferPointer { unsafe append(contentsOf: $0) }
    }
}

extension Span where Element == UInt8 {
    /// Whether the bytes at `offset` are `other`; false where they would pass the end.
    @inline(__always) func matches(_ other: Span<UInt8>, at offset: Int) -> Bool {
        let length = other.count
        guard offset >= 0, length <= count - offset else { return false }
        return length == 0 || withUnsafeBufferPointer { mine in
            other.withUnsafeBufferPointer { theirs in
                guard let a = mine.baseAddress, let b = theirs.baseAddress else { return false }
                return unsafe memcmp(a + offset, b, length) == 0
            }
        }
    }

    /// No byte past 0x7f. Every byte is read (no early exit), which is what lets the compiler vectorize the checked loop.
    @inline(__always) var isASCII: Bool {
        var all: UInt8 = 0
        for k in indices { all |= self[k] }
        return all < 0x80
    }

    /// `literal` at `offset` (a fixed piece of JSON).
    @inline(__always) func matches(_ literal: StaticString, at offset: Int) -> Bool {
        let length = literal.utf8CodeUnitCount
        guard offset >= 0, length <= count - offset else { return false }
        return length == 0 || withUnsafeBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return false }
            return unsafe memcmp(base + offset, literal.utf8Start, length) == 0
        }
    }

    /// The first `byte` at `start` or later.
    @inline(__always) func index(of byte: UInt8, from start: Int) -> Int? {
        guard start >= 0, start < count else { return nil }
        return withUnsafeBufferPointer { bytes -> Int? in
            guard let base = bytes.baseAddress else { return nil }
            guard let hit = unsafe memchr(base + start, Int32(clamping: byte), bytes.count - start) else { return nil }
            return unsafe base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
        }
    }

    /// The first `needle` at `start` or later.
    @inline(__always) func index(of needle: Span<UInt8>, from start: Int) -> Int? {
        guard start >= 0, start < count, !needle.isEmpty else { return nil }
        return withUnsafeBufferPointer { bytes -> Int? in
            needle.withUnsafeBufferPointer { wanted -> Int? in
                guard let base = bytes.baseAddress, let sought = wanted.baseAddress else { return nil }
                guard let hit = unsafe memmem(base + start, bytes.count - start, sought, wanted.count) else { return nil }
                return unsafe base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            }
        }
    }
}

extension Span where Element: BitwiseCopyable {
    /// A copy, for what outlives the call that lent the span.
    @inline(__always) var array: [Element] {
        withUnsafeBufferPointer { unsafe Array($0) }
    }
}

/// `strtod` of the whole of `bytes` (a number token a scanner has accepted), as `Number` reads it. The callers bound
/// the length; a token of up to 47 bytes takes no allocation.
func cNumber(_ bytes: Span<UInt8>) -> Double {
    let length = bytes.count
    return withUnsafeTemporaryAllocation(of: CChar.self, capacity: max(48, length + 1)) { buffer in
        for k in 0..<length { unsafe buffer[k] = CChar(bitPattern: bytes[k]) }
        unsafe buffer[length] = 0
        guard let base = buffer.baseAddress else { return .nan }
        return unsafe strtod(base, nil)
    }
}
