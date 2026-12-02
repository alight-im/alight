/// The encoder side of the LZRAVEN executable filters: detecting candidate
/// chunks and converting branch targets to the absolute form the decoder's
/// filters (`LZRavenExecutableFilters`) turn back. Positions are absolute
/// offsets in the input.
enum LZRavenExecutableFilterSelection {
    /// The word phase (0-3) at which the chunk holds the most `br`-family
    /// words (word & 0xff9ff000 == 0xd61f0000), the first phase on ties, or
    /// nil when that phase holds fewer than four.
    static func arm64Phase(_ bytes: [UInt8], start: Int, count: Int) -> Int? {
        var counts = [0, 0, 0, 0]
        var offset = 0
        while offset + 4 <= count {
            if load32(bytes, start + offset) & 0xff9f_f000 == 0xd61f_0000 { counts[offset & 3] += 1 }
            offset += 1
        }
        var phase = 0
        for candidate in 1..<4 where counts[phase] < counts[candidate] { phase = candidate }
        return counts[phase] >= 4 ? phase : nil
    }

    /// Whether the chunk holds at least four E8/E9 bytes whose third and
    /// fourth following bytes are both 0x00 or both 0xff; the scan moves two
    /// bytes past every E8/E9 byte and one past any other.
    static func hasX86Calls(_ bytes: [UInt8], start: Int, count: Int) -> Bool {
        var found = 0
        var offset = 0
        while offset + 5 <= count {
            if bytes[start + offset] & 0xfe == 0xe8 {
                let operandTop = UInt16(bytes[start + offset + 3]) | UInt16(bytes[start + offset + 4]) << 8
                if operandTop == 0 || operandTop == 0xffff { found += 1 }
                offset += 2
            } else {
                offset += 1
            }
        }
        return found >= 4
    }

    /// Converts BL and ADRP immediates from `start` to `end` (aligned words
    /// from `start`) to absolute targets.
    static func filterARM64Branches(_ bytes: inout [UInt8], from start: Int, to end: Int) {
        var position = start
        while position + 4 <= end {
            let word = load32(bytes, position)
            let offset = UInt32(truncatingIfNeeded: position)
            if word & 0xfc00_0000 == 0x9400_0000 {
                if (word &+ 0x80_0000) & 0x300_0000 == 0 {
                    let target = word &+ (offset >> 2)
                    let sign = (target >> 23) & 1
                    store32(&bytes, position, 0x9400_0000 | sign << 25 | sign << 24 | (target & 0xff_ffff))
                }
            } else if word & 0x9f00_0000 == 0x9000_0000 {
                if (word &+ 0x40_0000) & 0x80_0000 == 0 {
                    let page = (((word >> 3) & 0x1e1f_fffc) | ((word >> 29) & 3)) &+ (offset >> 12)
                    store32(
                        &bytes, position,
                        (word & 0x9000_001f) | ((page << 11) & 0x6000_0000) | ((page << 6) & 0x80_0000)
                            | ((page & 0x3_ffff) << 5))
                }
            }
            position += 4
        }
    }

    /// Converts E8/E9 operands whose top byte is 0x00 or 0xff from
    /// displacements to absolute 25-bit targets stored most significant
    /// byte first.
    static func filterX86Calls(_ bytes: inout [UInt8], from start: Int, to end: Int) {
        var position = start
        while position + 5 <= end {
            guard bytes[position] & 0xfe == 0xe8 else {
                position += 1
                continue
            }
            guard bytes[position + 4] == 0x00 || bytes[position + 4] == 0xff else {
                position += 4
                continue
            }
            let operand = position + 1
            let target = load32(bytes, operand) &+ UInt32(truncatingIfNeeded: operand)
            let signed = (target & 0x1ff_ffff) &- ((target << 1) & 0x200_0000)
            let swapped = (target & 0xff00) | ((target >> 16) & 0xff) | ((target & 0xff) << 16)
            store32(&bytes, operand, swapped | (signed & 0xff00_0000))
            position += 5
        }
    }

    private static func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func store32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt32.self) }
    }
}
