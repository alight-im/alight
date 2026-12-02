/// Decodes Microsoft "Plain LZ77" ([MS-XCA] sections 2.3–2.4) exactly like libcompression's
/// algorithm value `0xC10` (`_smb_lz77_decode_buffer`).
///
/// ## Format
///
/// The stream is a sequence of groups: a little-endian 32-bit flag word, then 32 items, most
/// significant bit first. A clear bit is one literal byte. A set bit is a little-endian 16-bit
/// token: bits 3–15 are `offset - 1` (1…8192) and bits 0–2 are the length field.
///
/// - Length field 0…6: `length = field + 3`.
/// - Length field 7: a nibble supplies more. Nibbles come from a shared byte that is read the
///   first time a nibble is needed (right after the token) and serves two tokens, low nibble
///   first. Nibble 0…14: `length = nibble + 10`.
/// - Nibble 15: the next byte `b`; if `b < 255`, `length = b + 25`. If `b == 255`, a 16-bit
///   value `v` follows; if `v == 0`, a 32-bit value `v` follows it. `v` must be at least 22, and
///   `length = v + 3`.
///
/// ## Rules (all failures return 0)
///
/// - Sources shorter than 4 bytes return 0 (so the empty stream needs its flag word).
/// - Decoding ends successfully only when a match bit is reached with the source exactly
///   exhausted; it returns the bytes produced. One stray byte left at that point is an error.
/// - A literal bit with no source byte left, or with a full destination, is an error.
/// - After 32 items the next flag word must fit in the source, otherwise it is an error.
/// - A cut-off nibble byte or extended length, an extended length below 22, an offset reaching
///   before the start of the output, or a match longer than the remaining destination is an
///   error. There is no partial result.
/// - There is no end marker besides source exhaustion, so trailing bytes are decoded as more
///   items (usually turning success into an error or extra output).
enum PlainLZ77BufferDecoder {
    /// Decodes `count` bytes of Plain LZ77 from `source` into `destination`, writing at most
    /// `capacity` bytes, and returns the number of bytes produced or 0 on any error.
    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count >= 4, capacity >= 0 else { return 0 }
        var flagPosition = 0
        var position = 0
        var nibbles: UInt32 = 1  // pending nibble byte | 0x100; 1 means none pending

        while true {
            var flags = readUInt32(source + flagPosition)
            var index = flagPosition + 4
            for _ in 0..<32 {
                defer { flags <<= 1 }
                if flags & 0x8000_0000 == 0 {
                    guard index < count, position < capacity else { return 0 }
                    destination[position] = source[index]
                    position += 1
                    index += 1
                    continue
                }
                guard count - index >= 2 else { return index == count ? position : 0 }
                let token = Int(source[index]) | Int(source[index + 1]) << 8
                var next = index + 2
                var length = token & 7
                if length == 7 {
                    if nibbles == 1 {
                        guard next < count else { return 0 }
                        nibbles = UInt32(source[next]) | 0x100
                        next += 1
                    }
                    let nibble = Int(nibbles & 0xF)
                    nibbles >>= 4
                    if nibble == 0xF {
                        guard next < count else { return 0 }
                        let byte = Int(source[next])
                        if byte != 0xFF {
                            next += 1
                            length = byte + 22
                        } else {
                            guard count - next >= 3 else { return 0 }
                            var value = Int(source[next + 1]) | Int(source[next + 2]) << 8
                            if value == 0 {
                                guard count - next >= 7 else { return 0 }
                                value = Int(readUInt32(source + next + 3))
                                next += 7
                            } else {
                                next += 3
                            }
                            guard value >= 22 else { return 0 }
                            length = value
                        }
                    } else {
                        length = nibble + 7
                    }
                }
                let offset = (token >> 3) + 1
                guard offset <= position else { return 0 }
                length += 3
                guard length <= capacity - position else { return 0 }
                LZNT1BufferDecoder.copyMatch(destination + position, offset: offset, length: length)
                position += length
                index = next
            }
            flagPosition = index
            guard count - flagPosition >= 4 else { return 0 }
        }
    }

    @inline(__always)
    private static func readUInt32(_ p: UnsafePointer<UInt8>) -> UInt32 {
        UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24
    }
}
