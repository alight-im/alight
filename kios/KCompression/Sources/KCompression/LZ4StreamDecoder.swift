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

    /// Copies exactly `count` bytes between regions that do not overlap. Nothing past the last
    /// byte is written: the bytes after a short block stay as they were, and they are observable
    /// once the block buffer becomes the history.
    @inline(__always)
    private static func copy(_ count: Int, from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let from = UnsafeRawPointer(source)
        let to = UnsafeMutableRawPointer(destination)
        if count >= 16 {
            // Whole 16-byte words, then one more ending on the last byte.
            var offset = 0
            while offset + 16 <= count {
                to.storeBytes(of: from.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self), toByteOffset: offset, as: SIMD16<UInt8>.self)
                offset += 16
            }
            let tail = from.loadUnaligned(fromByteOffset: count - 16, as: SIMD16<UInt8>.self)
            to.storeBytes(of: tail, toByteOffset: count - 16, as: SIMD16<UInt8>.self)
        } else if count >= 8 {
            let head = from.loadUnaligned(as: UInt64.self)
            let tail = from.loadUnaligned(fromByteOffset: count - 8, as: UInt64.self)
            to.storeBytes(of: head, as: UInt64.self)
            to.storeBytes(of: tail, toByteOffset: count - 8, as: UInt64.self)
        } else if count >= 4 {
            let head = from.loadUnaligned(as: UInt32.self)
            let tail = from.loadUnaligned(fromByteOffset: count - 4, as: UInt32.self)
            to.storeBytes(of: head, as: UInt32.self)
            to.storeBytes(of: tail, toByteOffset: count - 4, as: UInt32.self)
        } else {
            for index in 0..<count { destination[index] = source[index] }
        }
    }

    private static let wordSize = 16

    /// Copies `count` bytes a whole word at a time, writing up to `wordSize - 1` bytes past them.
    /// The source must be at least a word behind the destination, or outside it.
    @inline(__always)
    private static func copyWords(_ count: Int, from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let from = UnsafeRawPointer(source)
        let to = UnsafeMutableRawPointer(destination)
        var offset = 0
        repeat {
            to.storeBytes(of: from.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self), toByteOffset: offset, as: SIMD16<UInt8>.self)
            offset += wordSize
        } while offset < count
    }

    /// Copies a match of `count` bytes forward, one byte after another in effect: a source less
    /// than `count` bytes behind the destination repeats the bytes between them.
    @inline(__always)
    private static func copyMatch(_ count: Int, from source: UnsafePointer<UInt8>, to destination: UnsafeMutablePointer<UInt8>) {
        let period = UnsafePointer(destination) - source
        if period >= count {
            copy(count, from: source, to: destination)
        } else if period == 1 {
            destination.update(repeating: source.pointee, count: count)
        } else {
            // The first period, then the copied part doubled until the match is complete; every
            // piece starts a whole number of periods after the destination's start.
            copy(period, from: source, to: destination)
            var copied = period
            while copied < count {
                let piece = min(copied, count - copied)
                copy(piece, from: destination, to: destination + copied)
                copied += piece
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
        // Whole-word copies may write up to one word less a byte past what they copy, so they are
        // used only where that stays inside the staged block's buffer and the first 64 KiB of the
        // block buffer.
        let sourceSlackEnd = Self.blockLimit - Self.wordSize
        let destinationSlackEnd = 2 * Self.blockLimit - Self.wordSize
        let produced = window.withUnsafeMutableBufferPointer { window -> Int? in
            staging.withUnsafeBufferPointer { staging -> Int? in
                let w = window.baseAddress!
                let s = staging.baseAddress!
                while true {
                    // Its copies stay inside the first 64 KiB of the block buffer, where what
                    // they write past the block's end can be put back afterwards.
                    LZ4FastSequences.decode(s, &src, sourceEnd, w, &dst, 2 * Self.blockLimit, history: 0)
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
                    if literals <= sourceSlackEnd - src, literals <= destinationSlackEnd - dst {
                        Self.copyWords(literals, from: s + src, to: w + dst)
                    } else {
                        Self.copy(literals, from: s + src, to: w + dst)
                    }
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
                        Self.copyMatch(destinationEnd - dst, from: w + match, to: w + dst)
                        return destinationEnd - Self.blockLimit
                    }
                    if offset >= Self.wordSize, matchLength <= destinationSlackEnd - dst {
                        Self.copyWords(matchLength, from: w + match, to: w + dst)
                    } else {
                        Self.copyMatch(matchLength, from: w + match, to: w + dst)
                    }
                    dst += matchLength
                    if src >= sourceEnd { return dst - Self.blockLimit }
                }
            }
        }
        guard let produced else { return nil }
        // Whatever a copy wrote past the block's last byte is put back. When a block is decoded
        // the history still equals the first 64 KiB of the block buffer (it was copied from
        // there after the previous block), so the bytes are restored from the history.
        let end = Self.blockLimit + produced
        let spilled = min(max(Self.wordSize, LZ4FastSequences.overshoot), 2 * Self.blockLimit - end)
        if spilled > 0 {
            window.withUnsafeMutableBufferPointer {
                guard let base = $0.baseAddress else { return }
                (base + end).update(from: base + (end - Self.blockLimit), count: spilled)
            }
        }
        return produced
    }
}
