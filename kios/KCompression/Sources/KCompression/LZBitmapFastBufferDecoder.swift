/// A byte-exact reimplementation of libcompression's buffer decoder for the
/// undocumented "LZBITMAP fast" format, `COMPRESSION_ALGORITHM` values `0x600`,
/// `0x601` and `0x602` (the three values differ only in encoder effort; the
/// decoder is the same function, `_lzbitmap_fast_decode_buffer`).
///
/// ## Stream format
///
/// A stream is a sequence of blocks; all integers are little-endian. The
/// decoder keeps an output position and a *current distance*, which starts at
/// 8 and persists across blocks.
///
/// - **Raw block**: `ff ff <len:u16> 00` followed by `len` bytes copied
///   verbatim (`len` 1…65535).
/// - **End marker**: `ff ff 00 00 00` (a raw block of length 0).
/// - **Match block**: 128 output bytes as 16 groups of 8 bytes.
///   `<L:u16> <H:u16>`, then one *literal-mask* byte for each set bit of `L`
///   (in bit order), then one `u16` distance for each set bit of `H`, then
///   the literal bytes. For group `g`: when bit `g` of `H` is set the current
///   distance becomes the next distance from the list; the group's literal
///   mask is the next mask byte when bit `g` of `L` is set, otherwise 0. Byte
///   `j` of the group is the next literal byte when mask bit `j` is set,
///   otherwise the byte `distance` positions back in the output.
///   A block whose first word has `L == 0xffff` and a non-zero fifth byte is a
///   match block (16 mask bytes, the first non-zero), not a raw block.
///
/// The encoder always begins with a raw block of up to 8 bytes (so the initial
/// distance of 8 is valid) and ends with the end marker.
///
/// ## Decoder rules (all mirrored here)
///
/// - Returns 0 when `count` or `capacity` does not fit in 32 bits, or when
///   `capacity` is 0.
/// - Every block needs 5 readable source bytes at its start, or the result is 0.
/// - The end marker returns the bytes produced so far. Reaching `capacity`
///   returns `capacity` at once; no end marker is needed and the rest of the
///   source is never inspected.
/// - Raw block: the full `len` bytes must be present in the source (else 0),
///   even when only part of them fits; the copy is clamped to `capacity`.
/// - A group that is not all-literal (mask ≠ `0xff`) and whose distance
///   exceeds its output position fails the whole decode with 0.
/// - **Fast path** (output position + 128 ≤ `capacity` and 180 source bytes
///   available): the block is validated four groups at a time; each group
///   loads 8 bytes at `position - distance` *before* storing, so a distance
///   below 8 reads destination bytes that have not been written yet (their
///   prior contents). Distance 0 always reads prior contents.
/// - **Slow path** (otherwise): byte by byte, so short distances replicate as
///   in classic LZ77, with distance 0 still reading the byte's prior content.
///   The header (mask, distance lists) must fit in the source (else 0), and
///   each group's literals are bounds-checked before that group is written.
///
/// Consequently, for corrupt streams with distances below 8 the returned
/// bytes depend on what the caller's destination held, exactly as with Apple's
/// decoder; this port reproduces that by reading the same destination bytes.
///
/// Apple computes positions in 32-bit arithmetic, which overflows the
/// destination when `capacity` is within 64 KiB of 4 GiB; this port uses
/// non-wrapping bounds instead, so it stays memory-safe there.
enum LZBitmapFastBufferDecoder {
    /// Decodes `count` bytes at `source` into at most `capacity` bytes at
    /// `destination`, returning the number of bytes produced, or 0 on error.
    static func decode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        let sourceCount = UInt(bitPattern: count)
        let destinationCount = UInt(bitPattern: capacity)
        guard (sourceCount | destinationCount) >> 32 == 0, destinationCount != 0 else { return 0 }
        // Per-block group distances (16) and literal masks (16), allocated once per call.
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 32) { groups in
            var decoder = Decoder(
                source: source,
                sourceEnd: Int(sourceCount),
                destination: destination,
                capacity: Int(destinationCount),
                groups: groups.baseAddress!
            )
            return decoder.run()
        }
    }
}

/// The decoding state for one call: cursors, the current distance and the buffers.
private struct Decoder {
    let source: UnsafePointer<UInt8>
    let sourceEnd: Int
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    var input = 0
    var output = 0
    var distance = 8

    /// Outcome of decoding one match block.
    private enum BlockResult {
        case proceed
        case finished(Int)
    }

    /// Scratch for one block: group distances at 0..<16, literal masks at 16..<32.
    let groups: UnsafeMutablePointer<Int>

    init(
        source: UnsafePointer<UInt8>, sourceEnd: Int, destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        groups: UnsafeMutablePointer<Int>
    ) {
        self.groups = groups
        self.source = source
        self.sourceEnd = sourceEnd
        self.destination = destination
        self.capacity = capacity
    }

    mutating func run() -> Int {
        while true {
            guard input + 5 <= sourceEnd else { return 0 }
            let word = readUInt32(at: input)
            let literalBits = Int(word & 0xffff)
            let distanceBits = Int(word >> 16)
            if literalBits == 0xffff && source[input + 4] == 0 {
                guard distanceBits != 0 else { return output }
                guard input + 5 + distanceBits <= sourceEnd else { return 0 }
                let length = min(distanceBits, capacity - output)
                destination.advanced(by: output).update(from: source.advanced(by: input + 5), count: length)
                output += length
                input += 5 + length
            } else {
                let result = output + 128 <= capacity && input + 180 <= sourceEnd
                    ? decodeBlockFast(literalBits: literalBits, distanceBits: distanceBits)
                    : decodeBlockSlow(literalBits: literalBits, distanceBits: distanceBits)
                if case .finished(let produced) = result { return produced }
            }
            if output >= capacity { return output }
        }
    }

    /// The whole-block path: four quarters of four groups, each group built
    /// from one 8-byte destination load taken before the group is stored.
    private mutating func decodeBlockFast(literalBits: Int, distanceBits: Int) -> BlockResult {
        var maskCursor = input + 4
        var distanceCursor = maskCursor + literalBits.nonzeroBitCount
        var literal = distanceCursor + 2 * distanceBits.nonzeroBitCount
        let distances = groups
        let masks = groups + 16
        // Both lists are read for every group and the value kept only where the group's bit
        // is set; the reads stay inside the block's 52 header bytes.
        for group in 0..<16 {
            let hasDistance = distanceBits >> group & 1
            let listed = readUInt16(at: distanceCursor)
            distance = hasDistance != 0 ? listed : distance
            distanceCursor += 2 * hasDistance
            distances[group] = distance
            let hasMask = literalBits >> group & 1
            masks[group] = hasMask != 0 ? Int(source[maskCursor]) : 0
            maskCursor += hasMask
        }
        // The fast path has 180 source bytes from the block's start, the most a block takes,
        // so the 8-byte literal load of every group stays inside the source.
        let valid = LZBitmapLiteralExpansion.steps.withUnsafeBufferPointer { steps in
            guard let steps = steps.baseAddress else { return false }
            for quarter in stride(from: 0, to: 16, by: 4) {
                for lane in 0..<4 where distances[quarter + lane] > output + 8 * lane && masks[quarter + lane] != 0xff {
                    return false
                }
                for group in quarter..<quarter + 4 {
                    let mask = masks[group]
                    let origin = mask == 0xff ? 0 : output - distances[group]
                    let copied = UInt64(littleEndian: UnsafeRawPointer(destination + origin).loadUnaligned(as: UInt64.self))
                    let literals = UInt64(littleEndian: UnsafeRawPointer(source + literal).loadUnaligned(as: UInt64.self))
                    let bytes = LZBitmapLiteralExpansion.merge(
                        literals, into: copied, steps: steps + mask * LZBitmapLiteralExpansion.wordsPerMask)
                    literal += mask.nonzeroBitCount
                    UnsafeMutableRawPointer(destination + output).storeBytes(of: bytes.littleEndian, as: UInt64.self)
                    output += 8
                }
            }
            return true
        }
        guard valid else { return .finished(0) }
        input = literal
        return .proceed
    }

    /// The bounds-checked byte-by-byte path used near the end of either buffer.
    private mutating func decodeBlockSlow(literalBits: Int, distanceBits: Int) -> BlockResult {
        var maskCursor = input + 4
        var distanceCursor = maskCursor + literalBits.nonzeroBitCount
        var literal = distanceCursor + 2 * distanceBits.nonzeroBitCount
        guard literal <= sourceEnd else { return .finished(0) }
        for group in 0..<16 {
            if distanceBits >> group & 1 != 0 {
                distance = readUInt16(at: distanceCursor)
                distanceCursor += 2
            }
            var mask = 0
            if literalBits >> group & 1 != 0 {
                mask = Int(source[maskCursor])
                maskCursor += 1
            }
            guard literal + mask.nonzeroBitCount <= sourceEnd else { return .finished(0) }
            guard output >= distance || mask == 0xff else { return .finished(0) }
            for bit in 0..<8 {
                let byte: UInt8
                if mask >> bit & 1 != 0 {
                    byte = source[literal]
                    literal += 1
                } else {
                    byte = destination[output - distance]
                }
                destination[output] = byte
                output += 1
                if output == capacity { return .finished(capacity) }
            }
        }
        input = literal
        return .proceed
    }

    private func readUInt16(at offset: Int) -> Int {
        Int(source[offset]) | Int(source[offset + 1]) << 8
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        UInt32(readUInt16(at: offset)) | UInt32(readUInt16(at: offset + 2)) << 16
    }
}
