import Foundation

/// Recycles the large zero-filled buffers stream decoders work in.
///
/// A buffer comes back with the byte ranges its user wrote; those are cleared, so every buffer
/// handed out reads as zeros throughout, exactly like fresh `calloc` memory. A short stream then
/// costs clearing the little it touched instead of a fresh allocation whose release and reuse
/// fault in and clear every page. A few buffers of each size are kept; the rest are freed.
final class ZeroedBufferPool: @unchecked Sendable {
    static let shared = ZeroedBufferPool()

    private static let keptPerSize = 4

    /// Guards `available`; buffers are taken and returned from any thread.
    private let lock = NSLock()
    private var available: [Int: [UnsafeMutableRawPointer]] = [:]

    /// A zero-filled buffer of `size` bytes, or nil when allocation fails.
    func take(size: Int) -> UnsafeMutableRawPointer? {
        lock.lock()
        let recycled = available[size]?.popLast()
        lock.unlock()
        return recycled ?? calloc(size, 1)
    }

    /// Returns a buffer of `size` bytes whose writes all fell inside `dirty`.
    func give(_ buffer: UnsafeMutableRawPointer, size: Int, dirty: [Range<Int>]) {
        for range in dirty {
            let lower = max(range.lowerBound, 0)
            let upper = min(range.upperBound, size)
            if upper > lower { (buffer + lower).initializeMemory(as: UInt8.self, repeating: 0, count: upper - lower) }
        }
        lock.lock()
        if available[size, default: []].count < Self.keptPerSize {
            available[size, default: []].append(buffer)
            lock.unlock()
        } else {
            lock.unlock()
            free(buffer)
        }
    }
}
