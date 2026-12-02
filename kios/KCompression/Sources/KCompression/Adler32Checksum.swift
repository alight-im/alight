/// Adler-32 (RFC 1950) computed sixteen bytes at a time.
///
/// For blocks D_0 ... D_(k-1) of 16 bytes following running sums (a, b), with
/// column sums C = sum of D_j and prefix sums P = sum over j of (D_0 + ... + D_(j-1)):
/// a gains sum(C), and b gains 16k * a + 16 * sum(P) + dot(C, [16, 15, ..., 1]).
/// Chunks of at most 5552 bytes keep every lane far from overflow before the
/// sums are reduced modulo 65521.
enum Adler32Checksum {
    private static let modulus: UInt64 = 65521
    private static let chunk = 5552 & ~15
    private static let weights = SIMD16<UInt32>(16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1)

    /// Continues `adler` (1 for a fresh checksum) over `count` bytes.
    static func update(_ adler: UInt32, _ bytes: UnsafePointer<UInt8>, count: Int) -> UInt32 {
        var a = UInt64(adler & 0xFFFF)
        var b = UInt64(adler >> 16)
        var index = 0
        while count - index >= 16 {
            let blocks = min(count - index, chunk) >> 4
            var columns = SIMD16<UInt32>(repeating: 0)
            var prefixes = SIMD16<UInt32>(repeating: 0)
            for block in 0..<blocks {
                let vector = UnsafeRawPointer(bytes + index + block << 4).loadUnaligned(as: SIMD16<UInt8>.self)
                prefixes &+= columns
                columns &+= SIMD16<UInt32>(truncatingIfNeeded: vector)
            }
            b += UInt64(blocks) * 16 * a + 16 * UInt64(prefixes.wrappedSum()) + UInt64((columns &* weights).wrappedSum())
            a += UInt64(columns.wrappedSum())
            a %= modulus
            b %= modulus
            index += blocks << 4
        }
        while index < count {
            a += UInt64(bytes[index])
            b += a
            index += 1
        }
        a %= modulus
        b %= modulus
        return UInt32(b << 16 | a)
    }

    static func checksum(_ bytes: UnsafePointer<UInt8>, count: Int) -> UInt32 {
        update(1, bytes, count: count)
    }
}
