/// The platform's incremental LZ4 frame decoder (`lz4_stream_process`, decode side), reproduced
/// from libcompression so each call consumes, produces and reports what the platform does.
///
/// Blocks are staged whole: a block header (`bv41` compressed, `bv4-` raw, `bv4$` end) is read into
/// a 12-byte buffer, the block body into a staging buffer, and the block is decoded into a 64 KiB
/// (+128 byte) block buffer that follows a 64 KiB history. Output is copied out of the block buffer,
/// and only once all of it has left are the first 64 KiB of the block buffer copied over the history
/// (stale bytes past a short block included) and the next header read.
final class LZ4StreamDecoder {
    enum Result {
        case ok
        case end
        case error
    }

    private enum State {
        case header
        case rawBody
        case compressedBody
        case emit
        case end
        case failed
    }

    private static let blockLimit = 0x10000
    private static let blockBufferSize = 0x10000 + 0x80
    private static let compressedMagic: UInt32 = 0x3134_7662
    private static let rawMagic: UInt32 = 0x2D34_7662
    private static let endMagic: UInt32 = 0x2434_7662

    private var state = State.header
    private var header = [UInt8](repeating: 0, count: 12)
    private var headerCount = 0
    /// History (64 KiB) immediately followed by the block buffer, as in the platform's state.
    private var window = [UInt8](repeating: 0, count: blockLimit + blockBufferSize)
    private var staging = [UInt8](repeating: 0, count: blockLimit)
    private var bodySize = 0
    private var bodyCount = 0
    private var produced = 0
    private var emitted = 0

    private func headerWord(_ offset: Int) -> UInt32 {
        UInt32(header[offset]) | UInt32(header[offset + 1]) << 8 | UInt32(header[offset + 2]) << 16
            | UInt32(header[offset + 3]) << 24
    }

    /// Copies up to `wanted` input bytes into `destination` at `offset`, advancing the input.
    private static func take(
        _ wanted: Int, into destination: inout [UInt8], at offset: Int, _ availableIn: inout Int,
        _ nextIn: inout UnsafePointer<UInt8>
    ) -> Int {
        let count = min(availableIn, wanted)
        if count > 0 {
            destination.withUnsafeMutableBufferPointer { ($0.baseAddress! + offset).update(from: nextIn, count: count) }
            nextIn += count
            availableIn -= count
        }
        return count
    }

    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Result {
        while true {
            switch state {
            case .header:
                let needed: Int
                if headerCount <= 3 {
                    needed = 4
                } else {
                    switch headerWord(0) {
                    case Self.rawMagic: needed = 8
                    case Self.compressedMagic: needed = 12
                    case Self.endMagic:
                        state = .end
                        return .end
                    default:
                        state = .failed
                        return .error
                    }
                }
                if headerCount < needed {
                    let count = Self.take(needed - headerCount, into: &header, at: headerCount, &availableIn, &nextIn)
                    if count == 0 { return .ok }
                    headerCount += count
                    continue
                }
                let rawSize = Int(headerWord(4))
                if headerWord(0) == Self.rawMagic {
                    guard rawSize <= Self.blockLimit else {
                        state = .failed
                        return .error
                    }
                    bodySize = rawSize
                    bodyCount = 0
                    state = .rawBody
                } else {
                    let compressedSize = Int(headerWord(8))
                    guard compressedSize <= Self.blockLimit, rawSize <= Self.blockLimit else {
                        state = .failed
                        return .error
                    }
                    bodySize = compressedSize
                    bodyCount = 0
                    state = .compressedBody
                }
            case .rawBody:
                bodyCount += Self.take(
                    bodySize - bodyCount, into: &window, at: Self.blockLimit + bodyCount, &availableIn, &nextIn)
                if bodyCount < bodySize { return .ok }
                produced = bodySize
                emitted = 0
                state = .emit
            case .compressedBody:
                bodyCount += Self.take(bodySize - bodyCount, into: &staging, at: bodyCount, &availableIn, &nextIn)
                if bodyCount < bodySize { return .ok }
                guard let count = decodeBlock() else {
                    state = .failed
                    return .error
                }
                produced = count
                emitted = 0
                state = .emit
            case .emit:
                let count = min(availableOut, produced - emitted)
                if count > 0 {
                    window.withUnsafeBufferPointer {
                        nextOut.update(from: $0.baseAddress! + Self.blockLimit + emitted, count: count)
                    }
                    nextOut += count
                    availableOut -= count
                    emitted += count
                }
                if emitted < produced { return .ok }
                window.withUnsafeMutableBufferPointer {
                    $0.baseAddress!.update(from: $0.baseAddress! + Self.blockLimit, count: Self.blockLimit)
                }
                headerCount = 0
                state = .header
            case .end:
                return .end
            case .failed:
                return .error
            }
        }
    }

    /// Decodes the staged block into the block buffer like the platform's `lz4_decode`, returning
    /// the bytes produced or nil on a malformed sequence. Matches may reach back into the history.
    private func decodeBlock() -> Int? {
        let sourceEnd = bodySize
        let destinationEnd = Self.blockLimit + Self.blockBufferSize
        var src = 0
        var dst = Self.blockLimit
        guard dst < destinationEnd && src < sourceEnd else { return 0 }
        return window.withUnsafeMutableBufferPointer { window -> Int? in
            staging.withUnsafeBufferPointer { staging -> Int? in
                let w = window.baseAddress!
                let s = staging.baseAddress!
                while true {
                    let token = Int(s[src])
                    src += 1
                    var literals = token >> 4
                    if literals == 15 {
                        guard src < sourceEnd else { return nil }
                        while true {
                            let byte = Int(s[src])
                            src += 1
                            literals += byte
                            if byte != 255 { break }
                            guard src < sourceEnd else { return nil }
                        }
                    }
                    guard sourceEnd - src >= literals else { return nil }
                    if destinationEnd - dst < literals {
                        (w + dst).update(from: s + src, count: destinationEnd - dst)
                        return destinationEnd - Self.blockLimit
                    }
                    (w + dst).update(from: s + src, count: literals)
                    src += literals
                    dst += literals
                    if src >= sourceEnd { return dst - Self.blockLimit }
                    guard sourceEnd - src >= 2 else { return nil }
                    let offset = Int(s[src]) | Int(s[src + 1]) << 8
                    src += 2
                    guard offset != 0, dst - offset >= 0 else { return nil }
                    var matchLength = (token & 15) + 4
                    if matchLength == 19 {
                        guard src < sourceEnd else { return nil }
                        while true {
                            let byte = Int(s[src])
                            src += 1
                            matchLength += byte
                            if byte != 255 { break }
                            guard src < sourceEnd else { return nil }
                        }
                    }
                    let match = dst - offset
                    if destinationEnd - dst < matchLength {
                        for i in 0..<(destinationEnd - dst) { w[dst + i] = w[match + i] }
                        return destinationEnd - Self.blockLimit
                    }
                    for i in 0..<matchLength { w[dst + i] = w[match + i] }
                    dst += matchLength
                    if src >= sourceEnd { return dst - Self.blockLimit }
                }
            }
        }
    }
}
