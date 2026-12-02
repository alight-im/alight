import Foundation

/// LZRAVEN codec: an adaptive context-modelled LZ77 format with an rANS
/// entropy coder and executable-code filters. Streams open with the magic
/// 2b 00 ca ec and a 32-bit field whose low 26 bits are zero (the high bits
/// are an encoder hint). Blocks follow, each with a little-endian 32-bit
/// header: flags in the low 12 bits and the payload byte count above them.
/// A header below 0x1000 ends the stream. Flag bit 0 marks a verbatim
/// payload; otherwise the payload is compressed (`LZRavenBlockDecoder`).
/// Every block starts on a 512 KiB output boundary and holds at most 512 KiB;
/// the adaptive model carries over between blocks. Flag bits 1 and 2 select
/// the ARM64 and x86 filters for the block's chunk (`LZRavenExecutableFilters`),
/// bits 10 and up the ARM64 filter's start offset. Output that does not fit
/// the destination fails the whole decode. Empty input encodes as the magic
/// followed immediately by the terminator.
enum LZRavenCodec {

    static let blockCapacity = 0x80_000

    /// Decodes an LZRAVEN stream, returning the number of bytes written.
    static func decode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int
    ) -> Int {
        guard srcSize >= 12, srcSize < 1 << 32, load32(src, 0) == 0xecca_002b, load32(src, 4) & 0x3ff_ffff == 0
        else { return 0 }
        let capacity = min(dstSize, 0xffff_ffff)
        var model = LZRavenModel()
        var chunkFlags = [Int]()
        var header = 8
        var written = 0
        while true {
            let word = Int(load32(src, header))
            if word < 0x1000 {
                guard written > 0 else { return 0 }
                LZRavenExecutableFilters.apply(to: dst, count: written, chunkFlags: chunkFlags)
                return written
            }
            let size = word >> 12
            let payload = header + 4
            guard written < capacity, written % blockCapacity == 0, size <= srcSize - payload else { return 0 }
            chunkFlags.append(word & 0xfff)
            if word & 1 != 0 {
                guard size <= capacity - written else { return 0 }
                (dst + written).update(from: src + payload, count: size)
                written += size
            } else {
                do {
                    written += try LZRavenBlockDecoder.decode(
                        payload: src + payload, byteCount: size, model: &model,
                        destination: dst, capacity: capacity, start: written)
                } catch {
                    return 0
                }
            }
            header = payload + size
            guard header + 4 <= srcSize else { return 0 }
        }
    }

    private static func load32(_ source: UnsafePointer<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(source + offset).loadUnaligned(as: UInt32.self))
    }

    /// Encodes a stream (see `LZRavenEncoder`).
    static func encode(
        _ dst: UnsafeMutablePointer<UInt8>, _ dstSize: Int,
        _ src: UnsafePointer<UInt8>, _ srcSize: Int
    ) -> Int {
        LZRavenEncoder.encode(dst, capacity: dstSize, src, count: srcSize)
    }
}
