/// Placement of a row's literal bytes for the LZBITMAP decoders' whole-row paths.
///
/// A row is 8 bytes and its mask has one bit per byte: a set bit takes the next literal, a
/// clear bit keeps the byte copied from earlier output. The literals of a row are packed in
/// the stream, so the row's `n` literals have to move from the low `n` byte lanes of a word
/// to the lanes the mask selects. That is done in three steps moving lanes up by four, two
/// and one, each step driven by a word that depends only on the mask, so a row costs the
/// same whatever its mask is.
enum LZBitmapLiteralExpansion {
    /// Words per mask in `steps`.
    static let wordsPerMask = 4

    /// For each mask, four words: 0xFF in every lane the mask selects, then the lanes that
    /// take their byte from one, two and four lanes below.
    static let steps: [UInt64] = {
        var words = [UInt64](repeating: 0, count: 256 * wordsPerMask)
        for mask in 0..<256 {
            var remaining = UInt8(mask)
            var unsettled = ~remaining << 1
            words[mask * wordsPerMask] = lanes(of: remaining)
            for step in 0..<3 {
                var parity = unsettled ^ (unsettled << 1)
                parity ^= parity << 2
                parity ^= parity << 4
                let moved = parity & remaining
                words[mask * wordsPerMask + 1 + step] = lanes(of: moved)
                remaining = (remaining ^ moved) | (moved >> (1 << step))
                unsettled &= ~parity
            }
        }
        return words
    }()

    /// 0xFF in each byte lane whose bit is set in `bits`.
    private static func lanes(of bits: UInt8) -> UInt64 {
        var word: UInt64 = 0
        for lane in 0..<8 where bits >> lane & 1 != 0 { word |= 0xFF << UInt64(8 * lane) }
        return word
    }

    /// Returns `row` with the lanes selected by the mask replaced, in lane order, by the low
    /// bytes of `literals`. `steps` points at the mask's four words in `steps`.
    @inline(__always)
    static func merge(_ literals: UInt64, into row: UInt64, steps: UnsafePointer<UInt64>) -> UInt64 {
        var placed = literals
        placed = (placed & ~steps[3]) | ((placed << 32) & steps[3])
        placed = (placed & ~steps[2]) | ((placed << 16) & steps[2])
        placed = (placed & ~steps[1]) | ((placed << 8) & steps[1])
        return (row & ~steps[0]) | (placed & steps[0])
    }
}
