/// The platform's LZVN buffer encoder, byte for byte (0x900 with a 14-bit
/// hash, 0x901 with an 11-bit hash), over the shared `LZVNMatcher`.
///
/// Inputs under 8 bytes, and capacities under 8, encode to nothing. Every
/// bucket entry starts as position 0 with the input's first four bytes, and
/// positions 0 through length - 9 are visited, writing straight into the
/// destination with every write kept more than 8 bytes short of its
/// capacity (10 for literal runs). The first write that does not fit ends
/// the scan. A match still pending at the end is dropped; the remaining
/// literals must then fit, and the 8-byte end marker follows when the
/// output is still more than 8 bytes short of the capacity.
enum LZVNEncoder {
    static func encode(
        _ source: UnsafeBufferPointer<UInt8>, into destination: UnsafeMutableBufferPointer<UInt8>, hashBits: Int
    ) -> Int {
        guard destination.count >= 8, source.count > 7, let target = destination.baseAddress,
            let input = source.baseAddress
        else { return 0 }
        let sourceEnd = min(source.count, 0xffff_ffff)
        let matcher = LZVNMatcher(hashBits: hashBits, output: target, outputEnd: 0, outputLimit: destination.count - 8)
        matcher.reset(first: UInt32(littleEndian: UnsafeRawPointer(input).loadUnaligned(as: UInt32.self)))
        var position = 0
        _ = matcher.scan(input, current: &position, scanEnd: sourceEnd - 8, sourceEnd: sourceEnd)
        guard matcher.appendFinalLiterals(input, sourceEnd: sourceEnd), matcher.outputEnd < matcher.outputLimit
        else { return 0 }
        matcher.appendEndMarker()
        return matcher.outputEnd
    }
}
