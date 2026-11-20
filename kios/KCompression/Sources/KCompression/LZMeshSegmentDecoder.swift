/// Decoding state carried across the segments of one LZMESH stream: the
/// destination, the bytes written so far, and the recent-distance cache
/// (four entries, initially all 1, kept in move-to-front order).
struct LZMeshDecoder {
    let source: UnsafePointer<UInt8>
    let sourceCount: Int
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    private(set) var written = 0
    private var recentDistances: [UInt32] = [1, 1, 1, 1]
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
        for index in 0..<distanceCount {
            let code = area[layout.distanceCodes + index]
            let extraBits = Int(code >> 3)
            let extra = UInt32(truncatingIfNeeded: side.read(lane: index & 7, count: extraBits))
            let leading = (UInt32(8) << UInt32(extraBits)) | UInt32(code & 7)
            store32(leading &+ (extra << 3) &- 7, at: 4 * index)
        }

        // Every read is bounded only by the end of the token section, so a
        // damaged count reads on into the following sections.
        let tokenEnd = layout.tokens + tokenCount
        let segmentEnd = written + size
        let end = min(segmentEnd, capacity)
        var literal = layout.literals
        var extensionPosition = layout.extensions
        var distancePosition = 0
        var tokenPosition = layout.tokens

        func extended(_ field: UInt32, saturatedAt saturated: UInt32) -> UInt32 {
            guard field == saturated else { return field }
            var value = UInt32(area[extensionPosition])
            extensionPosition += 1
            if value == 0xff {
                value = load32(at: extensionPosition)
                extensionPosition += 4
            }
            return saturated &+ value
        }

        // the stream's first byte is an implicit literal
        if written == 0 {
            destination[0] = area[literal]
            written = 1
            literal += 1
        }

        // token: bits 7-6 literal count (3 extends); bit 5 set takes the next
        // distance with length bits 4-0 (31 extends), clear reuses recent
        // distance bits 4-3 with length bits 2-0 (7 extends); lengths add 2.
        // A literal run cut short by the segment end advances the literals
        // only by the bytes it wrote.
        while true {
            guard tokenPosition < tokenEnd, distancePosition < tokenEnd else { throw .malformed }
            let token = UInt32(area[tokenPosition])
            tokenPosition += 1
            let nextDistance = load32(at: distancePosition)
            let isNewDistance = token & 0x20 != 0
            if isNewDistance { distancePosition += 4 }
            guard extensionPosition < tokenEnd else { throw .malformed }
            let literalRun = extended(token >> 6, saturatedAt: 3)
            let saturated: UInt32 = isNewDistance ? 31 : 7
            let matchLength = extended(token & saturated, saturatedAt: saturated) &+ 2
            let distance: UInt32
            if isNewDistance {
                distance = nextDistance
                recentDistances.insert(distance, at: 0)
                recentDistances.removeLast()
            } else {
                distance = recentDistances.remove(at: Int(token >> 3 & 3))
                recentDistances.insert(distance, at: 0)
            }
            guard literal + Int(literalRun) < tokenEnd else { throw .malformed }
            let literalCopy = min(Int(literalRun), end - written)
            area.withUnsafeBufferPointer { buffer in
                (destination + written).update(from: buffer.baseAddress! + literal, count: literalCopy)
            }
            literal += literalCopy
            written += literalCopy
            if written == end { break }
            guard distance >= 1, Int(distance) <= written else { throw .malformed }
            copyMatch(distance: Int(distance), length: min(Int(matchLength), end - written))
            if written == end { break }
        }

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

    private func load32(at offset: Int) -> UInt32 {
        area.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private mutating func store32(_ value: UInt32, at offset: Int) {
        area.withUnsafeMutableBytes { $0.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt32.self) }
    }

    /// Copies `length` bytes from `distance` bytes back; overlapping copies
    /// repeat the pattern.
    private mutating func copyMatch(distance: Int, length: Int) {
        var remaining = length
        while remaining > 0 {
            let chunk = min(remaining, distance)
            (destination + written).update(from: destination + written - distance, count: chunk)
            written += chunk
            remaining -= chunk
        }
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
