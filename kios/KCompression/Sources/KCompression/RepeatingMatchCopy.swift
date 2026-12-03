/// Copies an LZ match whose source lies `offset` bytes behind its target in the same buffer.
///
/// A match may overlap its own output: with `offset < length` the bytes just written are read
/// again, so the last `offset` bytes repeat. The copy writes exactly `length` bytes and never
/// touches a byte past them, so a destination that is compared byte for byte afterwards holds
/// nothing a byte-by-byte copy would not have put there.
enum RepeatingMatchCopy {
    /// Writes `length` bytes at `target`, each equal to the byte `offset` before it.
    ///
    /// `offset` must be at least 1 and `target - offset` must lie inside the same buffer;
    /// `length` must fit in the buffer after `target`.
    @inline(__always)
    static func copy(to target: UnsafeMutablePointer<UInt8>, offset: Int, length: Int) {
        if offset >= length {
            // The source ends at or before the target: an ordinary copy.
            ExactCopy.copy(from: target - offset, to: target, count: length)
            return
        }
        var written = 0
        var stride = offset
        if offset < 8 {
            // The first eight bytes go one at a time. After them the output repeats with
            // period `offset`, so it also repeats with any multiple of it; the smallest
            // multiple of at least 8 reaches back no further than the bytes already written
            // (at most 14 behind, with `offset` bytes before the target and 8 after it).
            let head = min(length, 8)
            while written < head {
                target[written] = target[written - offset]
                written += 1
            }
            stride = offset * ((offset + 7) / offset)
        }
        // With a stride of 8 or more, an eight-byte word read `stride` behind the write
        // position ends at or before it, so it holds only finished bytes.
        let raw = UnsafeMutableRawPointer(target)
        while length - written >= 8 {
            let word = (raw + (written - stride)).loadUnaligned(as: UInt64.self)
            (raw + written).storeBytes(of: word, as: UInt64.self)
            written += 8
        }
        while written < length {
            target[written] = target[written - stride]
            written += 1
        }
    }
}
