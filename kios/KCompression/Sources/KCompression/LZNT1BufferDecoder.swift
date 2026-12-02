/// Decodes Microsoft LZNT1 ([MS-XCA] section 2.5) exactly like libcompression's
/// `COMPRESSION_LZNT1`-style algorithm value `0xC00` (`_smb_lznt1_decode_buffer`).
///
/// ## Format
///
/// The stream is a sequence of chunks. Each chunk starts with a little-endian 16-bit header:
/// bits 0–11 hold the chunk data size minus one, bits 12–14 must be `0b011` (signature), and
/// bit 15 says whether the data is compressed. A header of `0x0000` ends the stream.
///
/// An uncompressed chunk's data is copied verbatim. A compressed chunk's data is a sequence of
/// flag groups: one flag byte, then up to eight items, least significant bit first. A clear bit
/// is one literal byte; a set bit is a little-endian 16-bit token whose split between offset and
/// length depends on the chunk's current output position `p`: with
/// `shift = clz32(((p - 1) & 0xFFF) | 8) - 16` (12 at the start, falling to 4), the token's high
/// bits are `offset - 1` and its low `shift` bits are `length - 3`. Offsets count back from the
/// current position and may not reach before the start of the chunk's own output.
///
/// ## Rules (all failures return 0)
///
/// - An empty source returns 0. A source that ends exactly on a chunk boundary returns the total
///   produced so far; a lone trailing byte where a header would be is an error. Bytes after a
///   `0x0000` header are ignored.
/// - A header whose signature bits are not `0b011` is an error, and so is any chunk that follows
///   a chunk whose cumulative output is not a multiple of 4096 bytes.
/// - The chunk's data size must fit in the remaining source.
/// - An uncompressed chunk must fit entirely in the remaining destination.
/// - A literal with a full destination, a token cut off by the chunk's end, an offset reaching
///   before the chunk's start, or a match longer than the remaining destination is an error.
/// - Unused flag bits after the chunk's last item are ignored. The output position inside a
///   chunk is not limited to 4096; the shift formula uses it modulo 4096, as Apple's code does.
/// - There is no partial result: a full destination is an error, not a truncated success.
enum LZNT1BufferDecoder {
    /// Decodes `count` bytes of LZNT1 from `source` into `destination`, writing at most
    /// `capacity` bytes, and returns the number of bytes produced or 0 on any error.
    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count > 0, capacity >= 0 else { return 0 }
        var input = source
        var inputLeft = count
        var output = destination
        var outputLeft = capacity
        var total = 0

        while true {
            guard inputLeft >= 2 else { return 0 }
            let header = Int(input[0]) | Int(input[1]) << 8
            input += 2
            inputLeft -= 2
            if header == 0 { return total }
            guard header & 0x7000 == 0x3000, total & 0xFFF == 0 else { return 0 }
            let chunkSize = (header & 0xFFF) + 1
            guard chunkSize <= inputLeft else { return 0 }

            let produced: Int
            if header & 0x8000 == 0 {
                guard chunkSize <= outputLeft else { return 0 }
                output.update(from: input, count: chunkSize)
                produced = chunkSize
            } else {
                guard
                    let count = decodeCompressedChunk(
                        input, size: chunkSize, into: output, capacity: outputLeft)
                else { return 0 }
                produced = count
            }

            output += produced
            outputLeft -= produced
            input += chunkSize
            inputLeft -= chunkSize
            total += produced
            if inputLeft == 0 { return total }
        }
    }

    /// Decodes one compressed chunk; returns the bytes produced, or `nil` on error.
    private static func decodeCompressedChunk(
        _ chunk: UnsafePointer<UInt8>, size: Int,
        into output: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int? {
        var position = 0
        var index = 0
        while index < size {
            var flags = chunk[index]
            index += 1
            var bit = 0
            while bit < 8, index < size {
                if flags & 1 == 0 {
                    guard position < capacity else { return nil }
                    output[position] = chunk[index]
                    position += 1
                    index += 1
                } else {
                    guard size - index >= 2 else { return nil }
                    let token = UInt32(chunk[index]) | UInt32(chunk[index + 1]) << 8
                    let shift = UInt32(
                        truncatingIfNeeded: (((UInt32(truncatingIfNeeded: position) &- 1) & 0xFFF) | 8)
                            .leadingZeroBitCount) - 16
                    let offset = Int(token >> shift) + 1
                    guard offset <= position else { return nil }
                    let length = Int(token & ~(UInt32.max << shift)) + 3
                    guard length <= capacity - position else { return nil }
                    copyMatch(output + position, offset: offset, length: length)
                    position += length
                    index += 2
                }
                flags >>= 1
                bit += 1
            }
        }
        return position
    }

    /// Copies an LZ match byte by byte so overlapping offsets repeat the pattern.
    @inline(__always)
    static func copyMatch(_ target: UnsafeMutablePointer<UInt8>, offset: Int, length: Int) {
        if offset >= length {
            target.update(from: target - offset, count: length)
        } else {
            for i in 0..<length { target[i] = target[i - offset] }
        }
    }
}
