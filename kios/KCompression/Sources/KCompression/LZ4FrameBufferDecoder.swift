/// The platform's LZ4 frame buffer decoder (`lz4_decode_buffer` in libcompression), behind
/// `compression_decode_buffer` for 0x100.
///
/// It walks the frame's blocks straight into the destination:
///
/// - `bv4-` (a 4-byte raw size, then the bytes) is copied. If the destination has room for no more
///   than the block, it is filled and its full size returned.
/// - `bv41` (raw size, payload size, then an LZ4 block) runs `lz4_decode` over the payload with the
///   rest of the destination as its limit. Matches may reach back to the start of the destination.
///   A block that fills the destination returns the destination's full size. Otherwise it must
///   produce exactly its raw size and consume exactly its payload, or the call returns 0.
/// - `bv4$` ends the frame and returns the bytes written.
/// - Any other magic, a header or payload cut short, or a malformed sequence returns 0.
/// - Once the destination is full the walk stops and returns its size, even before `bv4$`.
enum LZ4FrameBufferDecoder {
    private static let endMagic: UInt32 = 0x2434_7662
    private static let rawMagic: UInt32 = 0x2D34_7662
    private static let compressedMagic: UInt32 = 0x3134_7662

    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        func load32(_ offset: Int) -> UInt32 {
            UInt32(source[offset]) | UInt32(source[offset + 1]) << 8 | UInt32(source[offset + 2]) << 16
                | UInt32(source[offset + 3]) << 24
        }
        var src = 0
        var dst = 0
        while dst < capacity {
            let available = count - src
            guard available >= 4 else { return 0 }
            switch load32(src) {
            case rawMagic:
                guard available >= 8 else { return 0 }
                let size = Int(load32(src + 4))
                src += 8
                guard count - src >= size else { return 0 }
                let room = capacity - dst
                let copied = Swift.min(room, size)
                (destination + dst).update(from: source + src, count: copied)
                if room <= size { return capacity }
                src += size
                dst += size
            case compressedMagic:
                guard available >= 12 else { return 0 }
                let rawSize = Int(load32(src + 4))
                let payloadSize = Int(load32(src + 8))
                src += 12
                guard count - src >= payloadSize else { return 0 }
                let blockStart = dst
                var payload = src
                guard decodeBlock(source, &payload, src + payloadSize, destination, &dst, capacity) else { return 0 }
                let produced = dst - blockStart
                if produced == capacity - blockStart { return capacity }
                guard produced == rawSize, payload - src == payloadSize else { return 0 }
                src = payload
            case endMagic:
                return dst
            default:
                return 0
            }
        }
        return dst
    }

    /// `lz4_decode`: decodes sequences from `src` until `sourceEnd` or until the destination fills
    /// (which succeeds with `dst` at `destinationEnd`). Returns false for a sequence that runs past
    /// the input, a zero offset, or an offset before the destination start.
    private static func decodeBlock(
        _ source: UnsafePointer<UInt8>, _ src: inout Int, _ sourceEnd: Int,
        _ destination: UnsafeMutablePointer<UInt8>, _ dst: inout Int, _ destinationEnd: Int
    ) -> Bool {
        guard dst < destinationEnd, src < sourceEnd else { return true }
        while true {
            let token = Int(source[src])
            src += 1
            var literals = token >> 4
            if literals == 15 {
                guard src < sourceEnd else { return false }
                while true {
                    let byte = Int(source[src])
                    src += 1
                    literals += byte
                    if byte != 255 { break }
                    guard src < sourceEnd else { return false }
                }
            }
            guard sourceEnd - src >= literals else { return false }
            if destinationEnd - dst < literals {
                (destination + dst).update(from: source + src, count: destinationEnd - dst)
                dst = destinationEnd
                return true
            }
            (destination + dst).update(from: source + src, count: literals)
            src += literals
            dst += literals
            if src >= sourceEnd { return true }
            guard sourceEnd - src >= 2 else { return false }
            let offset = Int(source[src]) | Int(source[src + 1]) << 8
            src += 2
            guard offset != 0, dst - offset >= 0 else { return false }
            var matchLength = (token & 15) + 4
            if matchLength == 19 {
                guard src < sourceEnd else { return false }
                while true {
                    let byte = Int(source[src])
                    src += 1
                    matchLength += byte
                    if byte != 255 { break }
                    guard src < sourceEnd else { return false }
                }
            }
            let match = dst - offset
            let copied = Swift.min(matchLength, destinationEnd - dst)
            for index in 0..<copied { destination[dst + index] = destination[match + index] }
            dst += copied
            if copied < matchLength { return true }
            if src >= sourceEnd { return true }
        }
    }
}
