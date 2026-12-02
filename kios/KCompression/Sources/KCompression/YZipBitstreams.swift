/// Bitstreams used by yzip: LSB-first bits packed into little-endian 32-bit
/// words. Writers mirror the platform's word-at-a-time store pattern so the
/// capacity checks that depend on the word cursor behave identically.

/// Writes LSB-first bits into 32-bit words of `buffer`, advancing `cursor` by
/// `step` bytes (4 forward, -4 backward) once a word is complete.
struct YZipWordWriter {
    var accumulator: UInt64
    var pending: Int
    var cursor: Int
    let step: Int

    init(cursor: Int, step: Int, accumulator: UInt64 = 0, pending: Int = 0) {
        self.cursor = cursor
        self.step = step
        self.accumulator = accumulator
        self.pending = pending
    }

    /// Appends the low `length` bits of `value` (`length` <= 32; `value` must
    /// already fit).
    mutating func put(_ value: UInt32, _ length: Int, into buffer: inout [UInt8]) {
        store32(UInt32(truncatingIfNeeded: accumulator), at: cursor, in: &buffer)
        accumulator = (accumulator >> UInt64(pending & 32)) &+ (UInt64(value) << UInt64(pending & 31))
        cursor += step * (pending >> 5)
        pending = (pending & 31) + length
    }

    /// Bytes still pending in the accumulator, as the platform rounds them.
    var pendingWordBytes: Int { (pending + 31) >> 3 }
}

func store32(_ value: UInt32, at offset: Int, in buffer: inout [UInt8]) {
    buffer[offset] = UInt8(truncatingIfNeeded: value)
    buffer[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    buffer[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    buffer[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

func store64(_ value: UInt64, at offset: Int, in buffer: inout [UInt8]) {
    store32(UInt32(truncatingIfNeeded: value), at: offset, in: &buffer)
    store32(UInt32(truncatingIfNeeded: value >> 32), at: offset + 4, in: &buffer)
}

func load32(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
    bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
}

/// Reads LSB-first bits from 32-bit words between `lowerBound` and
/// `upperBound`, forward from the low end or backward from the high end.
/// Words beyond the range read as zero.
struct YZipWordReader {
    private let bytes: UnsafeRawBufferPointer
    private var cursor: Int
    private let limit: Int
    private let forward: Bool
    private(set) var accumulator: UInt64 = 0
    private(set) var available = 0

    init(_ bytes: UnsafeRawBufferPointer, from start: Int, to end: Int, forward: Bool) {
        self.bytes = bytes
        self.forward = forward
        cursor = forward ? start : end
        limit = forward ? end : start
    }

    /// Seeds the accumulator directly (used where the format reads its first
    /// words by hand).
    mutating func seed(_ accumulator: UInt64, available: Int, cursor: Int) {
        self.accumulator = accumulator
        self.available = available
        self.cursor = cursor
    }

    private mutating func nextWord() -> UInt64 {
        if forward {
            guard cursor < limit else { return 0 }
            defer { cursor += 4 }
            return UInt64(load32(bytes, cursor))
        }
        guard cursor > limit else { return 0 }
        cursor -= 4
        return UInt64(load32(bytes, cursor))
    }

    /// Ensures at least 33 bits are buffered.
    mutating func refill() {
        if available <= 32 {
            accumulator |= nextWord() << UInt64(available)
            available += 32
        }
    }

    mutating func skip(_ count: Int) {
        accumulator >>= UInt64(count)
        available -= count
    }

    /// Reads `count` (<= 32) bits.
    mutating func read(_ count: Int) -> UInt32 {
        refill()
        let value = UInt32(truncatingIfNeeded: accumulator & ((UInt64(1) << UInt64(count)) - 1))
        skip(count)
        return value
    }

    /// Low 32 bits currently buffered (after a refill).
    var low32: UInt32 { UInt32(truncatingIfNeeded: accumulator) }
}
