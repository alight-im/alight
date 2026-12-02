/// Post-decode filters that restore relative branch targets in executable
/// code. Each 512 KiB chunk of output takes the flags of the block that
/// started it; chunks shorter than 64 bytes are left alone. Positions are
/// absolute offsets in the decoded output.
enum LZRavenExecutableFilters {
    static let chunkSize = 0x80_000

    /// Applies the filters selected by `chunkFlags` (one entry per chunk).
    static func apply(to output: UnsafeMutablePointer<UInt8>, count: Int, chunkFlags: [Int]) {
        var chunk = 0
        while chunk < count {
            let length = min(count - chunk, chunkSize)
            let flags = chunk / chunkSize < chunkFlags.count ? chunkFlags[chunk / chunkSize] : 0
            if length >= 64 {
                if flags & 4 != 0 {
                    restoreX86Calls(output, from: chunk, to: chunk + length)
                }
                if flags & 2 != 0 {
                    restoreARM64Branches(output, from: chunk + flags >> 10, to: chunk + length)
                }
            }
            chunk += chunkSize
        }
    }

    /// x86 E8/E9 operands whose top byte is 0x00 or 0xff hold a 25-bit
    /// absolute target, its low 24 bits stored most significant byte first;
    /// it becomes the little-endian displacement from the operand.
    private static func restoreX86Calls(_ output: UnsafeMutablePointer<UInt8>, from start: Int, to end: Int) {
        var position = start
        while position + 5 <= end {
            guard output[position] & 0xfe == 0xe8 else {
                position += 1
                continue
            }
            let operand = position + 1
            guard output[operand + 3] == 0x00 || output[operand + 3] == 0xff else {
                position = operand + 3
                continue
            }
            let word = load32(output, operand)
            var value = (word & 0x100_0000) &- UInt32(truncatingIfNeeded: operand)
                &+ (word & 0xff00) &+ (word & 0xff) << 16 &+ (word >> 16 & 0xff)
            value = (value & 0x1ff_ffff) &- (value << 1 & 0x200_0000)
            store32(output, operand, value)
            position = operand + 4
        }
    }

    /// ARM64 BL immediates within ±2^23 instructions and ADRP immediates
    /// within the matching page range are converted from absolute to
    /// position-relative, scanning aligned words from `start`.
    private static func restoreARM64Branches(_ output: UnsafeMutablePointer<UInt8>, from start: Int, to end: Int) {
        var position = start
        while position + 4 <= end {
            let word = load32(output, position)
            let offset = UInt32(truncatingIfNeeded: position)
            if word & 0xfc00_0000 == 0x9400_0000 {
                if (word &+ 0x80_0000) & 0x300_0000 == 0 {
                    let target = word &- offset >> 2
                    let sign = target >> 23 & 1
                    store32(output, position, 0x9400_0000 | sign << 25 | sign << 24 | target & 0xff_ffff)
                }
            } else if word & 0x9f00_0000 == 0x9000_0000 {
                if (word &+ 0x40_0000) & 0x80_0000 == 0 {
                    let page = (word >> 11 & 0x1c_0000 | word >> 5 & 0x3_ffff) &- offset >> 12
                    store32(
                        output, position,
                        word & 0x9000_001f | page << 29 | page << 4 & 0x80_0000 | page << 3 & 0x7f_ffe0)
                }
            }
            position += 4
        }
    }

    private static func load32(_ output: UnsafeMutablePointer<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(output + offset).loadUnaligned(as: UInt32.self))
    }

    private static func store32(_ output: UnsafeMutablePointer<UInt8>, _ offset: Int, _ value: UInt32) {
        UnsafeMutableRawPointer(output + offset).storeBytes(of: value.littleEndian, as: UInt32.self)
    }
}
