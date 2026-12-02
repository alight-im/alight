/// The integrity check of an xz block (`lzma_check` in liblzma), computed incrementally over the
/// block's uncompressed output and compared against the check field that follows the block.
///
/// Check IDs 0x00 (none), 0x01 (CRC32), 0x04 (CRC64) and 0x0A (SHA-256) are verified. The
/// reserved IDs are carried with their sizes from the xz specification but not verified, the way
/// liblzma treats checks it does not support.
struct XZIntegrityCheck {
    /// The check ID from the stream flags (0 through 15).
    let id: Int
    private var crc32: UInt32 = 0
    private var crc64: UInt64 = 0
    private var sha256 = SHA256Digest()

    init(id: Int) {
        self.id = id
    }

    /// The size in bytes of the check field for each check ID (`lzma_check_size`).
    static func size(of id: Int) -> Int {
        guard id > 0 else { return 0 }
        return 4 << ((id - 1) / 3)
    }

    /// Whether the check ID is one liblzma computes (`lzma_check_is_supported`).
    static func isSupported(_ id: Int) -> Bool {
        id == 0x00 || id == 0x01 || id == 0x04 || id == 0x0A
    }

    mutating func update(_ bytes: UnsafePointer<UInt8>, count: Int) {
        let buffer = UnsafeBufferPointer(start: bytes, count: count)
        switch id {
        case 0x01: crc32 = XZCRC32.update(crc32, buffer)
        case 0x04: crc64 = XZCRC64.update(crc64, buffer)
        case 0x0A: sha256.update(buffer)
        default: break
        }
    }

    /// The check field bytes the block must end with, for a supported check ID.
    func finish() -> [UInt8] {
        switch id {
        case 0x01: return withUnsafeBytes(of: crc32.littleEndian, Array.init)
        case 0x04: return withUnsafeBytes(of: crc64.littleEndian, Array.init)
        case 0x0A: return sha256.finish()
        default: return []
        }
    }
}

extension XZCRC32 {
    /// Continues a CRC-32 over `bytes`, in the convention of `lzma_crc32(buf, size, crc)`:
    /// `crc` is a finished value (0 to start) and so is the result.
    static func update(_ crc: UInt32, _ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            var value = ~crc
            for byte in bytes {
                value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
            }
            return ~value
        }
    }
}

/// CRC-64 (reflected ECMA-182 polynomial 0xC96C5795D7870F42) as used by xz check ID 0x04.
enum XZCRC64 {
    nonisolated(unsafe) static let table: [UInt64] = (0..<256).map { index in
        var value = UInt64(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (value >> 1) ^ 0xC96C_5795_D787_0F42 : value >> 1
        }
        return value
    }

    /// Continues a CRC-64 over `bytes`; `crc` is a finished value (0 to start) and so is the result.
    static func update(_ crc: UInt64, _ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        table.withUnsafeBufferPointer { table in
            var value = ~crc
            for byte in bytes {
                value = table[Int((value ^ UInt64(byte)) & 0xFF)] ^ (value >> 8)
            }
            return ~value
        }
    }
}

/// An incremental SHA-256 (FIPS 180-4), used by xz check ID 0x0A.
struct SHA256Digest {
    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    private var state: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    private var block = [UInt8](repeating: 0, count: 64)
    private var blockCount = 0
    private var totalCount: UInt64 = 0

    mutating func update(_ bytes: UnsafeBufferPointer<UInt8>) {
        totalCount &+= UInt64(bytes.count)
        for byte in bytes {
            block[blockCount] = byte
            blockCount += 1
            if blockCount == 64 {
                compress()
                blockCount = 0
            }
        }
    }

    /// The 32-byte digest of everything passed to `update`.
    func finish() -> [UInt8] {
        var copy = self
        let bitCount = totalCount &* 8
        var padding: [UInt8] = [0x80]
        padding += [UInt8](repeating: 0, count: (119 - blockCount) % 64)
        padding += withUnsafeBytes(of: bitCount.bigEndian, Array.init)
        padding.withUnsafeBufferPointer { copy.update($0) }
        return copy.state.flatMap { word in withUnsafeBytes(of: word.bigEndian, Array.init) }
    }

    private mutating func compress() {
        var schedule = [UInt32](repeating: 0, count: 64)
        for index in 0..<16 {
            schedule[index] =
                UInt32(block[index * 4]) << 24 | UInt32(block[index * 4 + 1]) << 16
                | UInt32(block[index * 4 + 2]) << 8 | UInt32(block[index * 4 + 3])
        }
        for index in 16..<64 {
            let s0 = schedule[index - 15].rotatedRight(7) ^ schedule[index - 15].rotatedRight(18) ^ (schedule[index - 15] >> 3)
            let s1 = schedule[index - 2].rotatedRight(17) ^ schedule[index - 2].rotatedRight(19) ^ (schedule[index - 2] >> 10)
            schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
        }
        var (a, b, c, d, e, f, g, h) = (state[0], state[1], state[2], state[3], state[4], state[5], state[6], state[7])
        for index in 0..<64 {
            let s1 = e.rotatedRight(6) ^ e.rotatedRight(11) ^ e.rotatedRight(25)
            let choice = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ choice &+ Self.roundConstants[index] &+ schedule[index]
            let s0 = a.rotatedRight(2) ^ a.rotatedRight(13) ^ a.rotatedRight(22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ majority
            (h, g, f, e, d, c, b, a) = (g, f, e, d &+ temp1, c, b, a, temp1 &+ temp2)
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }
}

extension UInt32 {
    fileprivate func rotatedRight(_ count: UInt32) -> UInt32 {
        (self >> count) | (self << (32 - count))
    }
}
