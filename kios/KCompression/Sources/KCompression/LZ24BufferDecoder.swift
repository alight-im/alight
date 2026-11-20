/// A decoder for libcompression's undocumented LZ24 format (algorithm values `0xA00`–`0xAFF`),
/// reproducing `compression_decode_buffer` on macOS 27 byte for byte.
///
/// ## Format
///
/// ```
/// stream := size:u32le block*
/// ```
/// `size` is the decoded byte count. The output is cut into blocks of `min(4096, bytes still to decode)`
/// bytes. Each block is one of:
///
/// - **Stored**: the two bytes `00 00`, then exactly the block's bytes, copied verbatim.
/// - **Compressed**: a sequence of tokens (the first token's low 16 bits are never zero) that
///   produce exactly the block's bytes. A token is 3 bytes, read as a little-endian 24-bit value `t`:
///   - bits 0–4: literal length `L` (0–31); the `L` literal bytes follow the token,
///   - bits 5–9: match length `M` (0–31),
///   - bits 10–23: match distance `D` (0–16383), counted back from the end of the literals.
///
///   The token writes the `L` literals, then copies `M` bytes starting `D` bytes back. A match may
///   reach into earlier blocks: distances are checked against the start of the whole output.
///
/// Apple's encoder emits only distances of at least 32, so its streams never overlap a match with
/// itself. For other streams the decoder copies in fixed chunks (each loaded whole before it is
/// stored), and this port reproduces those chunk copies exactly. With an overlap, a chunk can read
/// destination bytes this call has not written yet, so the result then depends on what the
/// destination held before the call, just as Apple's does.
///
/// ## Rules
///
/// The result is the decoded size on success and `0` on any failure. Bytes past the returned count
/// are unspecified and may be overwritten.
/// - `count < 4` → 0. `capacity < size` → 0. `size == 0` → 0.
/// - Before each block: fewer than 2 source bytes left → 0.
/// - Stored block: fewer than `block` source bytes after the marker → 0.
/// - Compressed block, while the block is unfinished: fewer than 3 source bytes left → 0;
///   `L + M` overrunning the block → 0; fewer than `L` source bytes after the token → 0;
///   `D` greater than the output produced so far (counted after the literals) → 0.
/// - Fast path: while at least 63 destination bytes remain past the write position and at least 35
///   source bytes remain, tokens are decoded with 32-byte literal and match copies and without the
///   length checks. A block that this overruns → 0.
/// - Trailing source bytes after the last block are ignored.
enum LZ24BufferDecoder {
    /// Fast-path chunk size for literal and match copies.
    private static let wideCopy = 32
    /// Largest block the format uses.
    private static let maximumBlockSize = 0x1000

    /// Decodes an LZ24 stream as `compression_decode_buffer` does for algorithm values
    /// `0xA00`–`0xAFF`. Every value in that range decodes identically.
    ///
    /// - Parameters:
    ///   - source: The encoded stream.
    ///   - count: The number of bytes in `source`.
    ///   - destination: The output buffer. It may be written up to `capacity` bytes even when
    ///     decoding fails.
    ///   - capacity: The number of writable bytes at `destination`.
    /// - Returns: The decoded size, or `0` when the stream is truncated, invalid, or does not fit.
    static func decode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        guard count >= 4 else { return 0 }
        var remaining = Int(readUInt32(source))
        guard capacity >= remaining, remaining != 0 else { return 0 }

        var sourceIndex = 4
        var blockStart = 0
        while true {
            let blockSize = min(remaining, maximumBlockSize)
            let sourceLeft = count - sourceIndex
            let destinationLeft = capacity - blockStart
            guard sourceLeft >= 2, destinationLeft >= blockSize else { return 0 }
            let blockEnd = blockStart + blockSize

            if readUInt16(source + sourceIndex) == 0 {
                sourceIndex += 2
                guard count - sourceIndex >= blockSize else { return 0 }
                destination.advanced(by: blockStart).update(from: source + sourceIndex, count: blockSize)
                sourceIndex += blockSize
            } else {
                var output = blockStart
                if destinationLeft >= 0x3F, sourceLeft >= 0x23 {
                    guard decodeFast(
                        source, count: count, sourceIndex: &sourceIndex,
                        into: destination, capacity: capacity, output: &output, blockEnd: blockEnd
                    ) else { return 0 }
                }
                guard decodeCareful(
                    source, count: count, sourceIndex: &sourceIndex,
                    into: destination, output: output, blockEnd: blockEnd
                ) else { return 0 }
            }

            blockStart = blockEnd
            remaining -= blockSize
            if remaining == 0 { return blockStart }
        }
    }

    /// Decodes tokens with 32-byte copies while both buffers have room for them.
    /// Returns `false` for a distance before the output start or a block overrun.
    private static func decodeFast(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        sourceIndex: inout Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int,
        output: inout Int,
        blockEnd: Int
    ) -> Bool {
        let limit = min(capacity - 0x3E, blockEnd)
        repeat {
            let token = readUInt32(source + sourceIndex)
            let literalLength = Int(token & 31)
            let matchLength = Int((token >> 5) & 31)
            let distance = Int((token >> 10) & 0x3FFF)
            copyChunk(to: destination + output, from: source + sourceIndex + 3, count: wideCopy)
            let matchStart = output + literalLength
            guard matchStart >= distance else { return false }
            sourceIndex += 3 + literalLength
            copyChunk(to: destination + matchStart, from: destination + matchStart - distance, count: wideCopy)
            output = matchStart + matchLength
        } while sourceIndex < count - 0x22 && output < limit
        return output <= blockEnd
    }

    /// Decodes tokens with exact-length copies until the block is complete, checking every bound.
    private static func decodeCareful(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        sourceIndex: inout Int,
        into destination: UnsafeMutablePointer<UInt8>,
        output: Int,
        blockEnd: Int
    ) -> Bool {
        var output = output
        while output < blockEnd {
            guard count - sourceIndex >= 3 else { return false }
            let header = Int(readUInt16(source + sourceIndex))
            let literalLength = header & 31
            let matchLength = (header >> 5) & 31
            guard blockEnd - output >= literalLength + matchLength else { return false }
            let literals = sourceIndex + 3
            guard count - literals >= literalLength else { return false }
            let distance = Int(readUInt16(source + sourceIndex + 1) >> 2)

            copyPowerOfTwoChunks(to: destination + output, from: source + literals, count: literalLength)
            let matchStart = output + literalLength
            sourceIndex = literals + literalLength
            guard matchStart >= distance else { return false }
            copyPowerOfTwoChunks(
                to: destination + matchStart, from: destination + matchStart - distance, count: matchLength
            )
            output = matchStart + matchLength
        }
        return true
    }

    /// Copies `count` (< 32) bytes as chunks of 16, 8, 4, 2 and 1 bytes, in that order, each chunk
    /// loaded whole before it is stored.
    private static func copyPowerOfTwoChunks(
        to target: UnsafeMutablePointer<UInt8>, from origin: UnsafePointer<UInt8>, count: Int
    ) {
        var offset = 0
        for size in [16, 8, 4, 2, 1] where count & size != 0 {
            copyChunk(to: target + offset, from: origin + offset, count: size)
            offset += size
        }
    }

    /// Copies one chunk with load-then-store semantics (`memmove`), as one vector load and store does.
    @inline(__always)
    private static func copyChunk(to target: UnsafeMutablePointer<UInt8>, from origin: UnsafePointer<UInt8>, count: Int) {
        UnsafeMutableRawPointer(target).copyMemory(from: origin, byteCount: count)
    }

    @inline(__always)
    private static func readUInt16(_ pointer: UnsafePointer<UInt8>) -> UInt16 {
        UInt16(pointer[0]) | UInt16(pointer[1]) << 8
    }

    @inline(__always)
    private static func readUInt32(_ pointer: UnsafePointer<UInt8>) -> UInt32 {
        UInt32(pointer[0]) | UInt32(pointer[1]) << 8 | UInt32(pointer[2]) << 16 | UInt32(pointer[3]) << 24
    }
}
