import Foundation

/// LZMESH codec: an LZ77 format with Huffman-coded sub-streams. Streams are a
/// sequence of typed segments terminated by a 0xff byte; an empty input
/// encodes as just the terminator. Every segment opens with its type byte and
/// a little-endian 32-bit uncompressed size. A type-0 segment carries its
/// payload verbatim and may cover the input at any size. A type-1 segment is
/// compressed (see `LZMeshDecoder.decodeCompressedSegment`); its sub-streams
/// must fit a 64 KiB working area, so compressible input spans several
/// segments, which share match history and the recent-distance cache.
enum LZMeshCodec {

    /// Decodes an LZMESH stream, returning the number of bytes written.
    static func decode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int
    ) -> Int {
        guard var decoder = LZMeshDecoder(source: src, sourceCount: srcSize, destination: dst, capacity: dstSize)
        else { return 0 }
        var inPos = 0
        while true {
            guard inPos < srcSize else { return 0 }
            let type = src[inPos]
            if type == 0xff {
                return decoder.written
            }
            guard inPos + 5 <= srcSize else { return 0 }
            let size = Int(src[inPos + 1]) | (Int(src[inPos + 2]) << 8)
                | (Int(src[inPos + 3]) << 16) | (Int(src[inPos + 4]) << 24)
            guard Int32(truncatingIfNeeded: size) >= 1 else { return 0 }
            if type == 0 {
                // a short source or a full destination clips the copy; decoding
                // resumes after the bytes actually copied
                inPos += 5 + decoder.appendVerbatim(from: inPos + 5, count: size)
                if decoder.written >= dstSize { return decoder.written }
                continue
            }
            guard type == 1 else { return 0 }
            do {
                switch try decoder.decodeCompressedSegment(at: inPos, size: size) {
                case .next(let next): inPos = next
                case .finished: return decoder.written
                }
            } catch {
                return 0
            }
        }
    }

    /// Encodes a stream at `level` (see `LZMeshEncoder`), byte-identical to the
    /// platform encoder.
    static func encode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int, level: Int = 5
    ) -> Int {
        LZMeshEncoder.encode(dst, capacity: dstSize, src, count: srcSize, level: level)
    }
}
