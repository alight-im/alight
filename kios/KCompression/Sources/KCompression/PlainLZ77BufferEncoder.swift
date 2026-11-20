/// Encodes Microsoft Plain LZ77 ([MS-XCA] section 2.3) byte-for-byte like libcompression's
/// algorithm value `0xC10` (`_smb_lz77_encode_buffer`).
///
/// ## Format
///
/// Groups of a little-endian 32-bit flag word followed by 32 items, most significant flag bit
/// first: a clear bit is a literal byte, a set bit a 16-bit token `(offset - 1) << 3 | field`.
/// Field values below 7 give `length = field + 3`; 7 continues into a shared nibble byte (low
/// nibble first; the byte is reserved right after the token that first needs it), then a byte
/// (`length - 25`, or 255), then 16 bits of `length - 3` (or 0 followed by 32 bits of it).
/// After the last item, the current flag bit and every remaining bit of the word are set: a
/// match bit with no source left ends the stream.
///
/// ## Algorithm
///
/// One 16384-entry hash table, zeroed per call. An entry holds the low 13 bits of a position
/// and, above them, the first 19 bits of the little-endian word there; the slot is the top 14
/// bits of `(word & 0xFFFFFF) * 0x9E3779B1`. Positions are rebuilt as the latest value with
/// those low 13 bits that is below `i` (for the `i + 1` lookup: at most `i`), so offsets stay
/// within 8192. At each position `i` with 4 source bytes left (`limit = count - 7`):
///
/// 1. Read the entries of positions `i` and `i + 1`, then record `i` in its slot.
/// 2. If the `i` tag matches and `i < limit`, measure the match 8 bytes at a time while
///    `i + length < limit` (the last equal word may overshoot to the end of the source).
/// 3. Lazy step: if the `i + 1` tag matches, measure the match at `i + 1` (0 when
///    `i + 1 >= limit`). If its candidate `c > 0`, `source[i] == source[c - 1]` and the first
///    length is at most this one, take `c - 1` with one more byte; otherwise, if the first
///    length is shorter, emit a literal.
/// 4. Lengths of 2 or less are literals; otherwise record `i + 1` in its slot and emit the
///    token. Match lengths are not capped.
///
/// ## Capacity rules
///
/// - A capacity below 18 returns 0, even for an empty source (which otherwise encodes as the
///   4-byte flag word `FF FF FF FF`).
/// - After every item the output plus 14 bytes must fit, else the call returns 0.
/// - Like Apple (`_smb_encode_buffer` passes 32-bit sizes), the source count and the capacity
///   are taken modulo 2^32.
enum PlainLZ77BufferEncoder {
    /// Encodes `count` bytes from `source` into `destination`, writing at most `capacity` bytes,
    /// and returns the number of bytes written, or 0 when the output does not fit.
    static func encode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count >= 0, capacity >= 0 else { return 0 }
        let count = Int(UInt32(truncatingIfNeeded: count))
        let capacity = Int(UInt32(truncatingIfNeeded: capacity))
        guard capacity >= 18 else { return 0 }
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 16384) { table in
            table.initialize(repeating: 0)
            return encode(source, count: count, into: destination, capacity: capacity,
                          table: table.baseAddress!)
        }
    }

    private static func encode(
        _ input: UnsafePointer<UInt8>, count: Int,
        into output: UnsafeMutablePointer<UInt8>, capacity: Int,
        table: UnsafeMutablePointer<UInt32>
    ) -> Int {
        let limit = max(count - 7, 0)
        var i = 0
        var o = 4
        var flagPosition = 0
        var flags: UInt64 = 1  // sentinel bit reaches bit 32 after 32 items
        // Nibble state: 0x1 marks an open slot at `nibblePosition`; each nibble shifts in below it.
        // 0x100 and above means the slot is full (or none was opened yet) and is written lazily.
        var nibbles: UInt32 = 0x100
        var nibblePosition = capacity - 1

        while true {
            if flags >> 32 != 0 {
                storeWord(UInt32(truncatingIfNeeded: flags), at: output + flagPosition)
                flagPosition = o
                o += 4
                flags = 1
            }
            flags <<= 1

            if i + 4 > count {
                if i == count { break }
                output[o] = input[i]
                o += 1
                i += 1
            } else {
                let word = UInt32(littleEndian: UnsafeRawPointer(input + i).loadUnaligned(as: UInt32.self))
                let next = word >> 8
                let slot = Int(((word & 0xFF_FFFF) &* 0x9E37_79B1) >> 18)
                let nextSlot = Int((next &* 0x9E37_79B1) >> 18)
                let entry = table[slot]
                let nextEntry = table[nextSlot]
                let position = UInt32(truncatingIfNeeded: i)
                var candidate = position & ~0x1FFF | entry & 0x1FFF
                if candidate >= position { candidate &-= 0x2000 }
                var nextCandidate = position & ~0x1FFF | nextEntry & 0x1FFF
                if nextCandidate > position { nextCandidate &-= 0x2000 }
                table[slot] = position & 0x1FFF | word << 13

                var length = 0
                if word & 0x7_FFFF == entry >> 13, position > candidate, i < limit {
                    length = matchLength(input + i, input + Int(candidate), position: i, limit: limit)
                }
                var literal = false
                // The rebuilt candidate never exceeds `i`; the check only keeps reads in bounds.
                if nextEntry >> 13 == next & 0x7_FFFF, nextCandidate <= position {
                    let nextLength =
                        i + 1 < limit
                        ? matchLength(input + i + 1, input + Int(nextCandidate), position: i + 1, limit: limit)
                        : 0
                    if nextCandidate != 0, input[i] == input[Int(nextCandidate) - 1], length <= nextLength {
                        length = nextLength + 1
                        candidate = nextCandidate - 1
                    } else if length < nextLength {
                        literal = true
                    }
                }

                if literal || length <= 2 {
                    output[o] = input[i]
                    o += 1
                    i += 1
                } else {
                    let extra = length - 3
                    let field = UInt32(min(extra, 7))
                    let token = UInt16(truncatingIfNeeded: (position &- candidate &- 1) << 3 &+ field)
                    table[nextSlot] = (position &+ 1) & 0x1FFF | next << 13
                    output[o] = UInt8(truncatingIfNeeded: token)
                    output[o + 1] = UInt8(truncatingIfNeeded: token >> 8)
                    i += length
                    o += 2
                    flags |= 1
                    if extra >= 7 {
                        if nibbles >= 0x100 {
                            output[nibblePosition] = UInt8(truncatingIfNeeded: (nibbles & 0xF) << 4 | (nibbles >> 4) & 0xF)
                            nibblePosition = o
                            o += 1
                            nibbles = 1
                        }
                        if length - 10 < 15 {
                            nibbles = UInt32(length - 10) | nibbles << 4
                        } else {
                            nibbles = 0xF | nibbles << 4
                            let byte = length - 25
                            output[o] = UInt8(min(byte, 255))
                            o += 1
                            if byte >= 255 {
                                if byte < 0xFFEA {
                                    output[o] = UInt8(truncatingIfNeeded: extra)
                                    output[o + 1] = UInt8(truncatingIfNeeded: extra >> 8)
                                    o += 2
                                } else {
                                    output[o] = 0
                                    output[o + 1] = 0
                                    storeWord(UInt32(truncatingIfNeeded: extra), at: output + o + 2)
                                    o += 6
                                }
                            }
                        }
                    }
                }
            }
            guard o + 14 <= capacity else { return 0 }
        }

        // Terminator: set the pending flag bit and every bit up to the sentinel.
        while true {
            let filled = flags | 1
            let full = flags >> 32 != 0
            flags = filled << 1
            if full {
                storeWord(UInt32(truncatingIfNeeded: filled), at: output + flagPosition)
                break
            }
        }
        var previous: UInt32
        repeat {
            previous = nibbles
            nibbles <<= 4
        } while previous < 0x100
        output[nibblePosition] = UInt8(truncatingIfNeeded: (previous >> 4) & 0xF | nibbles)
        return o
    }

    @inline(__always)
    private static func storeWord(_ value: UInt32, at pointer: UnsafeMutablePointer<UInt8>) {
        UnsafeMutableRawPointer(pointer).storeBytes(of: value.littleEndian, as: UInt32.self)
    }

    /// Returns the common-prefix length of `a` and `b`, comparing 8 bytes at a time and stopping
    /// once `position + length >= limit` (so the result may overshoot `limit` by up to 7, never
    /// past the end of the source). The caller guarantees `position < limit = count - 7`.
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
