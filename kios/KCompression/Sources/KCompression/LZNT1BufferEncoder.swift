/// Encodes Microsoft LZNT1 ([MS-XCA] section 2.5) byte-for-byte like libcompression's
/// algorithm value `0xC00` (`_smb_lznt1_encode_buffer`).
///
/// ## Algorithm
///
/// The source is cut into 4096-byte chunks (the last may be shorter). Each chunk is compressed
/// on its own — offsets never reach into an earlier chunk — and written as a 2-byte header
/// followed by flag groups (one flag byte, then eight literal bytes or 16-bit tokens, least
/// significant flag bit first). The stream ends with a `0x0000` header when two bytes of room
/// remain.
///
/// Matches come from one 8192-entry hash table, zeroed once per call and kept across chunks.
/// An entry holds a chunk-relative position (low 12 bits) and the first 20 bits of the 4-byte
/// little-endian word at that position (high 20 bits); the slot is the top 13 bits of
/// `(word & 0xFFFFFF) * 0x9E3779B1`. At each position `i` that has 4 source bytes left:
///
/// 1. Look up the slot of position `i` and, before overwriting it with `i`, the slot of `i + 1`.
/// 2. If the `i` entry's tag matches, its position is below `i` and `i < limit` (with
///    `limit = min(remaining source - 7, chunk length)`), measure the match 8 bytes at a time
///    while `i + length < limit` (the last equal word may overshoot).
/// 3. Lazy step: if the `i + 1` entry's tag matches and its position `c` is at most `i`,
///    measure the match at `i + 1` the same way (0 when `i + 1 >= limit`). If `c > 0`,
///    `source[i] == source[c - 1]` and the first length is at most this one, the match
///    becomes `c - 1` with one more byte; otherwise, if the first length is shorter, emit a
///    literal and move on (without recording `i + 1`).
/// 4. Clamp the length to the rest of the chunk; a length of 2 or less is a literal.
///    Otherwise record `i + 1` in its slot, clamp the length to the token's maximum
///    (`(1 << shift) + 2`, `shift = clz32(((i - 1) & 0xFFF) | 8) - 16`) and emit the token.
///
/// ## Capacity rules
///
/// - Each chunk needs at least 3 bytes of room, else the whole call returns 0.
/// - Before each item the encoder needs 3 bytes of room (flag byte plus token) beyond its
///   current output; when that fails the chunk is stored uncompressed instead.
/// - A compressed chunk is kept only when it is shorter than `length + 2` bytes; otherwise the
///   chunk is stored verbatim (header `0x3000 | (length - 1)`), which needs `length + 2` bytes
///   of room or the call returns 0.
/// - The terminator is written only when it fits, so the result may end without it.
/// - Like Apple (`_smb_encode_buffer` passes 32-bit sizes), the source count and the capacity
///   are taken modulo 2^32.
enum LZNT1BufferEncoder {
    /// Encodes `count` bytes from `source` into `destination`, writing at most `capacity` bytes,
    /// and returns the number of bytes written, or 0 when the output does not fit.
    static func encode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count >= 0, capacity >= 0 else { return 0 }
        // `_smb_encode_buffer` passes both sizes as 32-bit values.
        let sourceCount = Int(UInt32(truncatingIfNeeded: count))
        let capacity = Int(UInt32(truncatingIfNeeded: capacity))
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 8192) { table in
            table.initialize(repeating: 0)
            return encode(source, count: sourceCount, into: destination, capacity: capacity,
                          table: table.baseAddress!)
        }
    }

    private static func encode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        table: UnsafeMutablePointer<UInt32>
    ) -> Int {
        var input = source
        var remaining = count
        var output = destination
        var room = capacity
        var total = 0

        while remaining > 0 {
            let chunk = min(remaining, 4096)
            guard room >= 3 else { return 0 }
            let limit = max(min(remaining, chunk + 7) - 7, 0)
            let written = compressChunk(
                input, chunk: chunk, remaining: remaining, limit: limit,
                into: output, room: room, table: table)

            let used: Int
            if let written, written < chunk + 2 {
                storeHeader(UInt16(truncatingIfNeeded: (written - 3) | 0xB000), at: output)
                used = written
            } else {
                used = chunk + 2
                guard room >= used else { return 0 }
                storeHeader(UInt16(truncatingIfNeeded: (chunk - 1) | 0x3000), at: output)
                (output + 2).update(from: input, count: chunk)
            }
            output += used
            room -= used
            total += used
            input += chunk
            remaining -= chunk
        }
        if room >= 2 {
            storeHeader(0, at: output)
            total += 2
        }
        return total
    }

    /// Compresses one chunk into `output[3...]`, filling flag bytes as it goes, and returns the
    /// chunk's total size including its 2-byte header, or `nil` when it ran out of room.
    private static func compressChunk(
        _ input: UnsafePointer<UInt8>, chunk: Int, remaining: Int, limit: Int,
        into output: UnsafeMutablePointer<UInt8>, room: Int,
        table: UnsafeMutablePointer<UInt32>
    ) -> Int? {
        var i = 0
        var flagPosition = 2
        var o = 3
        var flags: UInt32 = 0x10000  // sentinel bit reaches bit 8 after eight items
        var overflowed = false

        while i < chunk {
            if room < o + 3 {
                overflowed = true
                break
            }
            if flags <= 0x1FF {
                output[flagPosition] = UInt8(truncatingIfNeeded: flags)
                flagPosition = o
                o += 1
                flags = 0x10000
            }
            flags >>= 1
            guard remaining >= i + 4 else {
                output[o] = input[i]
                o += 1
                i += 1
                continue
            }

            let word = loadWord(input + i)
            let next = word >> 8
            let slot = Int(((word & 0xFF_FFFF) &* 0x9E37_79B1) >> 19)
            let nextSlot = Int((next &* 0x9E37_79B1) >> 19)
            let entry = table[slot]
            let nextEntry = table[nextSlot]
            var candidate = Int(entry & 0xFFF)
            table[slot] = UInt32(truncatingIfNeeded: i) &+ (word << 12)

            var length = 0
            if word & 0xF_FFFF == entry >> 12, candidate < i, i < limit {
                length = matchLength(input + i, input + candidate, position: i, limit: limit)
            }
            let nextCandidate = Int(nextEntry & 0xFFF)
            if next & 0xF_FFFF == nextEntry >> 12, nextCandidate <= i {
                let nextLength =
                    i + 1 < limit
                    ? matchLength(input + i + 1, input + nextCandidate, position: i + 1, limit: limit) : 0
                if nextCandidate != 0, input[i] == input[nextCandidate - 1], length <= nextLength {
                    length = nextLength + 1
                    candidate = nextCandidate - 1
                } else if length < nextLength {
                    output[o] = input[i]
                    o += 1
                    i += 1
                    continue
                }
            }

            length = min(length, chunk - i)
            guard length > 2 else {
                output[o] = input[i]
                o += 1
                i += 1
                continue
            }
            table[nextSlot] = UInt32(truncatingIfNeeded: i + 1) &+ (next << 12)
            let shift = (UInt32(truncatingIfNeeded: i &- 1) & 0xFFF | 8).leadingZeroBitCount - 16
            length = min(length, (1 << shift) + 2)
            let token = UInt16(truncatingIfNeeded: ((i - candidate - 1) << shift) + length - 3)
            output[o] = UInt8(truncatingIfNeeded: token)
            output[o + 1] = UInt8(truncatingIfNeeded: token >> 8)
            o += 2
            i += length
            flags |= 0x80
        }

        while flags > 0x1FF { flags >>= 1 }
        output[flagPosition] = UInt8(truncatingIfNeeded: flags)
        return overflowed ? nil : o
    }

    @inline(__always)
    private static func storeHeader(_ value: UInt16, at output: UnsafeMutablePointer<UInt8>) {
        output[0] = UInt8(truncatingIfNeeded: value)
        output[1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    @inline(__always)
    private static func loadWord(_ pointer: UnsafePointer<UInt8>) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(pointer).loadUnaligned(as: UInt32.self))
    }

    /// Returns the common-prefix length of `a` and `b`, comparing 8 bytes at a time and stopping
    /// once `position + length >= limit` (so the result may overshoot `limit` by up to 7).
    /// The caller guarantees `position < limit <= count - 7`, so every load stays in bounds.
    @inline(__always)
    private static func matchLength(
        _ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, position: Int, limit: Int
    ) -> Int {
        var length = 0
        while true {
            let x = UInt64(littleEndian: UnsafeRawPointer(a + length).loadUnaligned(as: UInt64.self))
            let y = UInt64(littleEndian: UnsafeRawPointer(b + length).loadUnaligned(as: UInt64.self))
            if x != y { return length + (x ^ y).trailingZeroBitCount >> 3 }
            length += 8
            if position + length >= limit { return length }
        }
    }
}
