/// Output storage of the brotli encoder: a zero-initialized byte buffer and a bit position, written
/// the way brotli 1.0.9's `BrotliWriteBits` does.
///
/// A write ORs the new bits into the byte at the current position and stores the following seven
/// bytes outright, so every byte past the written bits reads zero. Rewinding the position (as the
/// encoder does when it replaces a compressed meta-block with an uncompressed one) relies on that.
struct BrotliEncoderBitStorage: ~Copyable {
    /// Slack past the last addressable byte, so an 8-byte store at the final position stays inside.
    private static let slack = 16

    private(set) var bytes: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    /// The bit position of the next write.
    var position: Int

    /// Allocates `capacity` usable bytes, all zero.
    init(capacity: Int) {
        self.capacity = capacity
        bytes = .allocate(capacity: capacity + Self.slack)
        bytes.initialize(repeating: 0, count: capacity + Self.slack)
        position = 0
    }

    deinit {
        bytes.deallocate()
    }

    /// Appends the low `count` bits of `value`, least significant first.
    @inline(__always)
    mutating func write(_ count: Int, _ value: UInt64) {
        let byte = position >> 3
        let merged = UInt64(bytes[byte]) | (value << UInt64(position & 7))
        UnsafeMutableRawPointer(bytes + byte).storeBytes(of: merged.littleEndian, as: UInt64.self)
        position += count
    }

    /// Appends the low `count` bits of `value`.
    @inline(__always)
    mutating func write(_ count: Int, _ value: Int) {
        write(count, UInt64(truncatingIfNeeded: value))
    }

    /// Moves to the next byte boundary and clears that byte (`JumpToByteBoundary`).
    mutating func jumpToByteBoundary() {
        position = (position + 7) & ~7
        bytes[position >> 3] = 0
    }

    /// Clears the byte at a byte-aligned position (`BrotliWriteBitsPrepareStorage`).
    mutating func prepareStorage() {
        bytes[position >> 3] = 0
    }

    /// Rewinds to `newPosition`, keeping only the bits below it in its byte (`RewindBitPosition`).
    mutating func rewind(to newPosition: Int) {
        let mask = UInt8(truncatingIfNeeded: (1 << (newPosition & 7)) - 1)
        bytes[newPosition >> 3] &= mask
        position = newPosition
    }

    /// Copies `count` bytes to the current byte-aligned position and advances past them.
    mutating func appendBytes(_ source: UnsafePointer<UInt8>, count: Int) {
        (bytes + (position >> 3)).update(from: source, count: count)
        position += count << 3
    }

    /// Overwrites `count` bits at an earlier position without moving the write position (`UpdateBits`).
    mutating func updateBits(_ count: Int, _ value: UInt32, at bitPosition: Int) {
        var remaining = count
        var bits = value
        var pos = bitPosition
        while remaining > 0 {
            let bytePosition = pos >> 3
            let unchangedBits = pos & 7
            let changedBits = min(remaining, 8 - unchangedBits)
            let totalBits = unchangedBits + changedBits
            let mask = ~((UInt32(1) << UInt32(totalBits)) &- 1) | ((UInt32(1) << UInt32(unchangedBits)) - 1)
            let unchanged = UInt32(bytes[bytePosition]) & mask
            let changed = bits & ((UInt32(1) << UInt32(changedBits)) - 1)
            bytes[bytePosition] = UInt8(truncatingIfNeeded: (changed << UInt32(unchangedBits)) | unchanged)
            remaining -= changedBits
            bits >>= UInt32(changedBits)
            pos += changedBits
        }
    }

    /// The byte at `index`.
    subscript(index: Int) -> UInt8 {
        get { bytes[index] }
        set { bytes[index] = newValue }
    }

    /// The completed bytes, `position >> 3` of them.
    var completedBytes: UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: bytes, count: position >> 3)
    }
}
