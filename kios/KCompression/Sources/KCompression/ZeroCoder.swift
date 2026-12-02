import Foundation

/// Zero-coder: a byte-packing transform that compresses runs of data containing
/// zero bytes. The stream is a sequence of groups; each group covers up to eight
/// source bytes as one bitmap byte followed by the nonzero bytes in order. Bit i
/// of the bitmap (bit 0 first) is set when source byte i of the group is nonzero.
/// The final partial group has its unused high bits set.

/// Compresses `srcSize` bytes into the zero-coder format.
///
/// - Parameters:
///   - dst: destination buffer.
///   - dstCapacity: capacity of the destination buffer. The call fails when
///     it is below 9, or when fewer than 9 bytes remain after any full
///     eight-byte group (even the last one), as on the platform.
///   - src: source buffer.
///   - srcSize: number of source bytes.
/// - Returns: the number of bytes written, or 0 on failure.
public func zero_coder_encode(
    _ dst: UnsafeMutablePointer<UInt8>, _ dstCapacity: Int,
    _ src: UnsafePointer<UInt8>, _ srcSize: Int
) -> Int {
    guard dstCapacity >= 9 else { return 0 }
    var outPos = 0
    var inPos = 0
    // Full eight-byte groups; each must leave nine bytes of output slack.
    while inPos + 8 <= srcSize {
        let bitmapPos = outPos
        var bitmap: UInt8 = 0
        outPos += 1
        for bit in 0..<8 {
            let byte = src[inPos + bit]
            if byte != 0 {
                bitmap |= 1 << UInt8(bit)
                dst[outPos] = byte
                outPos += 1
            }
        }
        dst[bitmapPos] = bitmap
        inPos += 8
        guard dstCapacity - outPos >= 9 else { return 0 }
    }
    // Final partial group of at most seven bytes, which the slack always
    // holds; unused high bits are set.
    if inPos < srcSize {
        var bitmap = UInt8.max << UInt8(srcSize & 7)
        let bitmapPos = outPos
        outPos += 1
        for bit in 0..<(srcSize - inPos) {
            let byte = src[inPos + bit]
            if byte != 0 {
                dst[outPos] = byte
                outPos += 1
                bitmap |= 1 << UInt8(bit)
            }
        }
        dst[bitmapPos] = bitmap
    }
    return outPos
}

/// Decompresses a zero-coder stream.
///
/// - Parameters:
///   - dst: destination buffer.
///   - dstCapacity: capacity of the destination buffer.
///   - src: source buffer holding the compressed stream.
///   - srcSize: number of compressed bytes.
/// - Returns: the number of bytes written. Decoding stops when the output buffer
///   is full or the input is exhausted, whichever comes first.
public func zero_coder_decode(
    _ dst: UnsafeMutablePointer<UInt8>, _ dstCapacity: Int,
    _ src: UnsafePointer<UInt8>, _ srcSize: Int
) -> Int {
    var outPos = 0
    var inPos = 0
    while inPos < srcSize, outPos < dstCapacity {
        let bitmap = src[inPos]
        inPos += 1
        for bit in 0..<8 {
            if outPos >= dstCapacity {
                return outPos
            }
            if bitmap & UInt8(1 << bit) != 0 {
                if inPos >= srcSize {
                    return outPos
                }
                dst[outPos] = src[inPos]
                inPos += 1
            } else {
                dst[outPos] = 0
            }
            outPos += 1
        }
    }
    return outPos
}
