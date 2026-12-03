/// Decoding state carried across the segments of one LZMESH stream: the
/// destination, the bytes written so far, and the recent-distance cache
/// (four entries, initially all 1, kept in move-to-front order).
struct LZMeshDecoder {
    let source: UnsafePointer<UInt8>
    let sourceCount: Int
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    private(set) var written = 0
    private var recentDistances: (UInt32, UInt32, UInt32, UInt32) = (1, 1, 1, 1)
    /// The working area every compressed segment stages its sub-streams in
    /// (see `decodeCompressedSegment`); it persists across segments, so
    /// alignment gaps keep what an earlier segment left there.
    private var area = [UInt8](repeating: 0, count: 0x10000)

    init(
        source: UnsafePointer<UInt8>, sourceCount: Int,
        destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) {
        self.source = source
        self.sourceCount = sourceCount
        self.destination = destination
        self.capacity = capacity
    }

    enum SegmentOutcome {
        /// The segment decoded completely; the next one starts at this input position.
        case next(Int)
        /// The destination is full.
        case finished
    }

    /// Copies a verbatim segment payload, clipped to the destination and source.
    mutating func appendVerbatim(from start: Int, count: Int) -> Int {
        let taken = min(count, capacity - written, sourceCount - start)
        if taken > 0 {
            (destination + written).update(from: source + start, count: taken)
            written += taken
        }
        return taken
    }

    /// Decodes the compressed segment whose type byte is at `start` and
    /// whose uncompressed size is `size`.
    ///
    /// Layout after the type byte and LE32 size: LE16 `offA` and `offB`
    /// (relative to the type byte); the sub-stream bytes from +9 to `offA`;
    /// the side bitstream from `offA` to `offB`; then a 10-byte header of LE16
    /// fields — sub-stream modes (3 bits each: literals, tokens, extensions,
    /// distances), token count, extension byte count, literal count and
    /// distance count. A sub-stream is raw (mode 0), one repeated byte
    /// (mode 1) or Huffman-coded in the side bitstream (mode 2).
    mutating func decodeCompressedSegment(at start: Int, size: Int) throws(LZMeshDecodeError) -> SegmentOutcome {
        guard start + 9 <= sourceCount else { throw .malformed }
        let offsetA = le16(start + 5)
        let offsetB = le16(start + 7)
        let header = start + offsetB
        guard header + 11 <= sourceCount, offsetA >= 9, offsetA <= offsetB, size > offsetB else {
            throw .malformed
        }
        let modes = le16(header)
        let tokenCount = le16(header + 2)
        let extensionCount = le16(header + 4)
        let literalCount = le16(header + 6)
        let distanceCount = le16(header + 8)
        guard tokenCount != 0, size >= tokenCount, tokenCount >= distanceCount,
            size >= extensionCount, size >= literalCount,
            Self.fitsScratch(
                distances: distanceCount, extensions: extensionCount,
                literals: literalCount, tokens: tokenCount)
        else { throw .malformed }

        var side = try LZMeshSideBitstream(
            source: source, count: sourceCount, start: start + offsetA, end: header)
        var cursor = start + 9
        let limit = start + offsetA
        func subStream(mode: Int, count: Int) throws(LZMeshDecodeError) -> [UInt8] {
            switch mode {
            case 0:
                guard cursor + count <= limit else { throw .malformed }
                defer { cursor += count }
                return Array(UnsafeBufferPointer(start: source + cursor, count: count))
            case 1:
                guard cursor < limit else { throw .malformed }
                defer { cursor += 1 }
                return [UInt8](repeating: source[cursor], count: count)
            case 2:
                guard offsetA != offsetB else { throw .malformed }
                return try side.decodeHuffmanStream(count: count)
            default:
                throw .malformed
            }
        }
        // Stage the sub-streams in the working area: distance values (four
        // bytes each), then the distance codes, extensions, literals and
        // tokens, each section starting on a 32-byte boundary.
        let layout = Self.layout(
            distances: distanceCount, extensions: extensionCount, literals: literalCount, tokens: tokenCount)
        for (section, mode, count) in [
            (layout.literals, modes & 7, literalCount), (layout.tokens, modes >> 3 & 7, tokenCount),
            (layout.extensions, modes >> 6 & 7, extensionCount), (layout.distanceCodes, modes >> 9 & 7, distanceCount),
        ] {
            let bytes = try subStream(mode: mode, count: count)
            area.replaceSubrange(section..<(section + count), with: bytes)
        }

        // distance code: high five bits n, low three bits b; the value is
        // ((8 | b) << n) + 8 * (n extra bits from lane j mod 8) - 7
        try side.checkBounds()
        area.withUnsafeMutableBytes { staged in
            guard let bytes = staged.baseAddress else { return }
            side.expandDistanceCodes(bytes + layout.distanceCodes, count: distanceCount, into: bytes)
        }

        let tokenEnd = layout.tokens + tokenCount
        let segmentEnd = written + size
        var tokens = TokenCursor(
            position: written, literal: layout.literals, extensionPosition: layout.extensions,
            distancePosition: 0, tokenPosition: layout.tokens, recent: recentDistances)
        let wellFormed = area.withUnsafeBytes { staged -> Bool in
            guard let bytes = staged.baseAddress else { return false }
            return Self.runTokens(
                bytes, tokenEnd: tokenEnd, into: destination, end: min(segmentEnd, capacity),
                outputEnd: capacity, cursor: &tokens)
        }
        let literal = tokens.literal
        let extensionPosition = tokens.extensionPosition
        let distancePosition = tokens.distancePosition
        let tokenPosition = tokens.tokenPosition
        written = tokens.position
        recentDistances = tokens.recent
        guard wellFormed else { throw .malformed }

        let extensionEnd = layout.extensions + extensionCount
        let literalEnd = layout.literals + literalCount
        let distanceEnd = 4 * distanceCount
        if segmentEnd > capacity {
            guard tokenPosition <= tokenEnd, extensionPosition <= extensionEnd, literal <= literalEnd,
                distancePosition <= distanceEnd
            else { throw .malformed }
            return .finished
        }
        guard tokenPosition == tokenEnd, extensionPosition == extensionEnd, literal == literalEnd,
            distancePosition == distanceEnd
        else { throw .malformed }
        return segmentEnd == capacity ? .finished : .next(header + 10)
    }

    /// Where the token loop stands in the staged sections and the output, and the recent
    /// distances it has built up.
    private struct TokenCursor {
        var position: Int
        var literal: Int
        var extensionPosition: Int
        var distancePosition: Int
        var tokenPosition: Int
        var recent: (UInt32, UInt32, UInt32, UInt32)
    }

    /// A token field, or its extended value when it holds `saturated`: the next extension
    /// byte is added, and an extension byte of 0xff is followed by a 32-bit value added to it.
    @inline(__always)
    private static func extended(
        _ field: UInt32, saturatedAt saturated: UInt32, _ bytes: UnsafeRawPointer, _ extensionPosition: inout Int
    ) -> UInt32 {
        guard field == saturated else { return field }
        var value = UInt32(bytes.load(fromByteOffset: extensionPosition, as: UInt8.self))
        extensionPosition += 1
        if value == 0xff {
            value = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: extensionPosition, as: UInt32.self))
            extensionPosition += 4
        }
        return saturated &+ value
    }

    /// Runs the tokens staged at `bytes` until the output reaches `end`; returns false when
    /// the sections are damaged. `cursor` holds the state on entry and where the loop stopped.
    ///
    /// A token's bits 7-6 are the literal count (3 extends). Bit 5 set takes the next
    /// distance, with the length in bits 4-0 (31 extends); clear reuses the recent distance
    /// that bits 4-3 select, with the length in bits 2-0 (7 extends). Lengths add 2. A
    /// literal run cut short by the segment end advances the literals only by the bytes it
    /// wrote.
    ///
    /// Every read is bounded only by the end of the token section, so a damaged count reads
    /// on into the following sections. The sections end at least 0xa10 bytes before the end
    /// of the area, which covers the widest read past a position below the token end.
    private static func runTokens(
        _ bytes: UnsafeRawPointer, tokenEnd: Int, into output: UnsafeMutablePointer<UInt8>, end: Int,
        outputEnd: Int, cursor: inout TokenCursor
    ) -> Bool {
        var position = cursor.position
        var literal = cursor.literal
        var extensionPosition = cursor.extensionPosition
        var distancePosition = cursor.distancePosition
        var tokenPosition = cursor.tokenPosition
        var recent = cursor.recent
        defer {
            cursor = TokenCursor(
                position: position, literal: literal, extensionPosition: extensionPosition,
                distancePosition: distancePosition, tokenPosition: tokenPosition, recent: recent)
        }

        // the stream's first byte is an implicit literal
        if position == 0 {
            output[0] = bytes.load(fromByteOffset: literal, as: UInt8.self)
            position = 1
            literal += 1
        }

        while true {
            guard tokenPosition < tokenEnd, distancePosition < tokenEnd else { return false }
            let token = UInt32(bytes.load(fromByteOffset: tokenPosition, as: UInt8.self))
            tokenPosition += 1
            let isNewDistance = token & 0x20 != 0
            var distance: UInt32 = 0
            if isNewDistance {
                distance = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: distancePosition, as: UInt32.self))
                distancePosition += 4
            }
            guard extensionPosition < tokenEnd else { return false }
            let literalRun = Int(extended(token >> 6, saturatedAt: 3, bytes, &extensionPosition))
            let saturated: UInt32 = isNewDistance ? 31 : 7
            let matchLength = Int(extended(token & saturated, saturatedAt: saturated, bytes, &extensionPosition) &+ 2)
            // The distance moves to the front of the recent four.
            if isNewDistance {
                recent = (distance, recent.0, recent.1, recent.2)
            } else {
                switch token >> 3 & 3 {
                case 0: distance = recent.0
                case 1:
                    distance = recent.1
                    recent = (distance, recent.0, recent.2, recent.3)
                case 2:
                    distance = recent.2
                    recent = (distance, recent.0, recent.1, recent.3)
                default:
                    distance = recent.3
                    recent = (distance, recent.0, recent.1, recent.2)
                }
            }
            guard literal + literalRun < tokenEnd else { return false }
            let literalCopy = min(literalRun, end - position)
            if literalCopy <= 16, outputEnd - position >= 16 {
                // A short run with 16 writable bytes is one 16-byte copy; the bytes past
                // the run are overwritten by what follows or lie beyond the reported size.
                Self.copy16(from: bytes + literal, to: output + position)
            } else {
                (output + position).update(
                    from: (bytes + literal).assumingMemoryBound(to: UInt8.self), count: literalCopy)
            }
            literal += literalCopy
            position += literalCopy
            if position == end { return true }
            guard distance >= 1, Int(distance) <= position else { return false }
            let matchCopy = min(matchLength, end - position)
            Self.copyMatch(
                to: output + position, distance: Int(distance), count: matchCopy, room: outputEnd - position)
            position += matchCopy
            if position == end { return true }
        }
    }

    /// Writes `count` bytes at `target` from `distance` bytes back, as a byte-by-byte forward
    /// copy would; overlapping copies repeat the pattern. `room` is the writable space at
    /// `target`.
    ///
    /// A match at least 16 bytes back is copied in 16-byte steps when the last step fits in
    /// `room`; the bytes past `count` are overwritten by what follows or lie beyond the reported
    /// size. Any other match is copied exactly: each pass copies the bytes already known, which
    /// doubles the repeating span.
    @inline(__always)
    private static func copyMatch(to target: UnsafeMutablePointer<UInt8>, distance: Int, count: Int, room: Int) {
        let match = target - distance
        if distance >= 16, room - count >= 15 {
            var done = 0
            repeat {
                copy16(from: UnsafeRawPointer(match + done), to: target + done)
                done += 16
            } while done < count
            return
        }
        if distance == 1 {
            target.update(repeating: match.pointee, count: count)
            return
        }
        var done = 0
        while done < count {
            let step = min(distance + done, count - done)
            (target + done).update(from: match, count: step)
            done += step
        }
    }

    @inline(__always)
    private static func copy16(from source: UnsafeRawPointer, to destination: UnsafeMutablePointer<UInt8>) {
        let low = source.loadUnaligned(as: UInt64.self)
        let high = source.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: low, as: UInt64.self)
        UnsafeMutableRawPointer(destination).storeBytes(of: high, toByteOffset: 8, as: UInt64.self)
    }

    private func le16(_ offset: Int) -> Int {
        Int(source[offset]) | Int(source[offset + 1]) << 8
    }

    /// Section offsets in the 64 KiB working area: distance values, then
    /// distance codes, extensions, literals and tokens on 32-byte
    /// boundaries. Segments whose sections, plus 0xa10 bytes for code
    /// tables, exceed the area are rejected.
    private static func layout(distances: Int, extensions: Int, literals: Int, tokens: Int)
        -> (distanceCodes: Int, extensions: Int, literals: Int, tokens: Int)
    {
        func aligned(_ value: Int) -> Int { (value + 31) & ~31 }
        let distanceCodes = aligned(4 * distances)
        let extensionStart = aligned(distanceCodes + distances)
        let literalStart = extensionStart + aligned(extensions)
        let tokenStart = literalStart + aligned(literals)
        return (distanceCodes, extensionStart, literalStart, tokenStart)
    }

    private static func fitsScratch(distances: Int, extensions: Int, literals: Int, tokens: Int) -> Bool {
        let sections = layout(distances: distances, extensions: extensions, literals: literals, tokens: tokens)
        return (sections.tokens + tokens + 31) & ~31 + 0xa10 <= 0x10000
    }
}
