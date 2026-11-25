/// Decoding state carried across the segments of one LZMESH stream: the
/// destination, the bytes written so far, and the recent-distance cache
/// (four entries, initially all 1, kept in move-to-front order).
struct LZMeshDecoder: ~Copyable {
    let source: UnsafePointer<UInt8>
    let sourceCount: Int
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    private(set) var written = 0
    private var recentDistances: (UInt32, UInt32, UInt32, UInt32) = (1, 1, 1, 1)
    /// The working area every compressed segment stages its sub-streams in
    /// (see `decodeCompressedSegment`), followed by the side bitstream's
    /// scratch. The area starts zero-filled and persists across segments, so
    /// alignment gaps keep what an earlier segment left there.
    private let area: UnsafeMutableRawPointer
    /// End of the part of the working area that segments have written.
    private var stagedEnd = 0

    private static let areaSize = 0x10000
    private static let allocationSize = areaSize + LZMeshSideBitstream.scratchSize

    /// Returns nil when the working area cannot be allocated.
    init?(
        source: UnsafePointer<UInt8>, sourceCount: Int,
        destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) {
        guard let area = ZeroedBufferPool.shared.take(size: Self.allocationSize) else { return nil }
        self.area = area
        self.source = source
        self.sourceCount = sourceCount
        self.destination = destination
        self.capacity = capacity
    }

    deinit {
        ZeroedBufferPool.shared.give(
            area, size: Self.allocationSize,
            dirty: [0..<stagedEnd, Self.areaSize..<Self.allocationSize])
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
            source: source, count: sourceCount, start: start + offsetA, end: header,
            scratch: area + Self.areaSize)
        // Stage the sub-streams in the working area: distance values (four
        // bytes each), then the distance codes, extensions, literals and
        // tokens, each section starting on a 32-byte boundary.
        let layout = Self.layout(
            distances: distanceCount, extensions: extensionCount, literals: literalCount, tokens: tokenCount)
        stagedEnd = max(stagedEnd, layout.tokens + tokenCount)
        let hasSide = offsetA != offsetB
        var cursor = start + 9
        let limit = start + offsetA
        try stage(modes & 7, count: literalCount, at: layout.literals, &cursor, limit, &side, hasSide)
        try stage(modes >> 3 & 7, count: tokenCount, at: layout.tokens, &cursor, limit, &side, hasSide)
        try stage(modes >> 6 & 7, count: extensionCount, at: layout.extensions, &cursor, limit, &side, hasSide)
        try stage(modes >> 9 & 7, count: distanceCount, at: layout.distanceCodes, &cursor, limit, &side, hasSide)

        // distance code: high five bits n, low three bits b; the value is
        // ((8 | b) << n) + 8 * (n extra bits from lane j mod 8) - 7
        try side.checkBounds()
        side.expandDistanceCodes(area + layout.distanceCodes, count: distanceCount, into: area)

        let tokenEnd = layout.tokens + tokenCount
        let segmentEnd = written + size
        var tokens = TokenCursor(
            position: written, literal: layout.literals, extensionPosition: layout.extensions,
            distancePosition: 0, tokenPosition: layout.tokens, recent: recentDistances)
        let wellFormed = Self.runTokens(
            area, tokenEnd: tokenEnd, into: destination, end: min(segmentEnd, capacity),
            outputEnd: capacity, cursor: &tokens)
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

    /// Stages one sub-stream of `count` bytes at `section` of the working area: raw bytes
    /// (mode 0) or one repeated byte (mode 1) taken from the sub-stream bytes at `cursor`,
    /// which end at `limit`, or a Huffman-coded stream (mode 2) from the side bitstream.
    private func stage(
        _ mode: Int, count: Int, at section: Int, _ cursor: inout Int, _ limit: Int,
        _ side: inout LZMeshSideBitstream, _ hasSide: Bool
    ) throws(LZMeshDecodeError) {
        let target = (area + section).assumingMemoryBound(to: UInt8.self)
        switch mode {
        case 0:
            guard cursor + count <= limit else { throw .malformed }
            target.update(from: source + cursor, count: count)
            cursor += count
        case 1:
            guard cursor < limit else { throw .malformed }
            target.update(repeating: source[cursor], count: count)
            cursor += 1
        case 2:
            guard hasSide else { throw .malformed }
            try side.decodeHuffmanStream(count: count, into: target)
        default:
            throw .malformed
        }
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
        // The extension byte is loaded either way and counted only for a saturated field.
        let isSaturated: UInt32 = field == saturated ? 1 : 0
        var value = UInt32(bytes.load(fromByteOffset: extensionPosition, as: UInt8.self)) & (0 &- isSaturated)
        extensionPosition &+= Int(isSaturated)
        if value == 0xff {
            value = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: extensionPosition, as: UInt32.self))
            extensionPosition &+= 4
        }
        return field &+ value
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
        var (recent0, recent1, recent2, recent3) = cursor.recent
        defer {
            cursor = TokenCursor(
                position: position, literal: literal, extensionPosition: extensionPosition,
                distancePosition: distancePosition, tokenPosition: tokenPosition,
                recent: (recent0, recent1, recent2, recent3))
        }

        // the stream's first byte is an implicit literal
        if position == 0 {
            output[0] = bytes.load(fromByteOffset: literal, as: UInt8.self)
            position = 1
            literal += 1
        }
        cursor = TokenCursor(
            position: position, literal: literal, extensionPosition: extensionPosition,
            distancePosition: distancePosition, tokenPosition: tokenPosition,
            recent: (recent0, recent1, recent2, recent3))
        runInteriorTokens(bytes, tokenEnd: tokenEnd, into: output, interiorEnd: min(end, outputEnd - 31), cursor: &cursor)
        position = cursor.position
        literal = cursor.literal
        extensionPosition = cursor.extensionPosition
        distancePosition = cursor.distancePosition
        tokenPosition = cursor.tokenPosition
        (recent0, recent1, recent2, recent3) = cursor.recent

        while true {
            guard tokenPosition < tokenEnd, distancePosition < tokenEnd else { return false }
            let token = UInt32(bytes.load(fromByteOffset: tokenPosition, as: UInt8.self))
            tokenPosition &+= 1
            // The token's fields are data, so its choices are made by selection rather than
            // by branching: the next distance value is loaded whether or not the token takes
            // it, which the bounds above cover.
            let isNewDistance = token & 0x20 != 0
            let staged = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: distancePosition, as: UInt32.self))
            distancePosition &+= isNewDistance ? 4 : 0
            guard extensionPosition < tokenEnd else { return false }
            let literalRun = Int(extended(token >> 6, saturatedAt: 3, bytes, &extensionPosition))
            let saturated: UInt32 = isNewDistance ? 31 : 7
            let matchLength = Int(extended(token & saturated, saturatedAt: saturated, bytes, &extensionPosition) &+ 2)
            // The distance moves to the front of the recent four. A new distance behaves as
            // the last recent one would after being replaced by the new value.
            let selector = isNewDistance ? 3 : token >> 3 & 3
            let last = isNewDistance ? staged : recent3
            let pair = selector >= 2 ? UInt64(recent2) | UInt64(last) << 32 : UInt64(recent0) | UInt64(recent1) << 32
            let distance = UInt32(truncatingIfNeeded: pair >> UInt64(32 * (selector & 1)))
            recent3 = selector == 3 ? recent2 : recent3
            recent2 = selector >= 2 ? recent1 : recent2
            recent1 = selector >= 1 ? recent0 : recent1
            recent0 = distance
            guard literal &+ literalRun < tokenEnd else { return false }
            let literalCopy = min(literalRun, end &- position)
            Self.copyLiterals(from: bytes + literal, to: output + position, count: literalCopy, outputEnd - position)
            literal &+= literalCopy
            position &+= literalCopy
            if position == end { return true }
            guard distance >= 1, Int(distance) <= position else { return false }
            let matchCopy = min(matchLength, end &- position)
            Self.copyMatch(to: output + position, distance: Int(distance), count: matchCopy, outputEnd - position)
            position &+= matchCopy
            if position == end { return true }
        }
    }

    /// Runs the tokens that are well formed and whose runs end before `interiorEnd`, an
    /// output position at most the end of the segment and at least 31 bytes before the end
    /// of the output, and stops in front of the first other token, leaving it to `runTokens`.
    ///
    /// Neither run of such a token is cut short, so the output advances by the token's own
    /// counts, and both runs are copied in 16-byte steps: the bytes past a run are
    /// overwritten by what follows or lie beyond the reported size, and a literal run's
    /// last step reads at most 15 bytes past it, inside the working area. A match less
    /// than 16 bytes back first has a whole number of its repeating spans, 16 bytes or
    /// more, written byte by byte, and then continues from that far back.
    private static func runInteriorTokens(
        _ bytes: UnsafeRawPointer, tokenEnd: Int, into output: UnsafeMutablePointer<UInt8>, interiorEnd: Int,
        cursor: inout TokenCursor
    ) {
        var position = cursor.position
        var literal = cursor.literal
        var extensionPosition = cursor.extensionPosition
        var distancePosition = cursor.distancePosition
        var tokenPosition = cursor.tokenPosition
        var (recent0, recent1, recent2, recent3) = cursor.recent
        while tokenPosition < tokenEnd, distancePosition < tokenEnd, extensionPosition < tokenEnd {
            let token = UInt32(bytes.load(fromByteOffset: tokenPosition, as: UInt8.self))
            let isNewDistance = token & 0x20 != 0
            let staged = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: distancePosition, as: UInt32.self))
            var extensionNext = extensionPosition
            let literalRun = Int(extended(token >> 6, saturatedAt: 3, bytes, &extensionNext))
            let saturated: UInt32 = isNewDistance ? 31 : 7
            let matchLength = Int(extended(token & saturated, saturatedAt: saturated, bytes, &extensionNext) &+ 2)
            let selector = isNewDistance ? 3 : token >> 3 & 3
            let last = isNewDistance ? staged : recent3
            let pair = selector >= 2 ? UInt64(recent2) | UInt64(last) << 32 : UInt64(recent0) | UInt64(recent1) << 32
            let distance = Int(truncatingIfNeeded: UInt32(truncatingIfNeeded: pair >> UInt64(32 * (selector & 1))))
            let matchStart = position &+ literalRun
            guard literal &+ literalRun < tokenEnd, matchStart &+ matchLength < interiorEnd,
                distance >= 1, distance <= matchStart
            else { break }
            tokenPosition &+= 1
            distancePosition &+= isNewDistance ? 4 : 0
            extensionPosition = extensionNext
            recent3 = selector == 3 ? recent2 : recent3
            recent2 = selector >= 2 ? recent1 : recent2
            recent1 = selector >= 1 ? recent0 : recent1
            recent0 = UInt32(truncatingIfNeeded: distance)

            copy16(from: bytes + literal, to: output + position)
            if literalRun > 16 {
                var done = 16
                repeat {
                    copy16(from: bytes + literal + done, to: output + position + done)
                    done &+= 16
                } while done < literalRun
            }
            literal &+= literalRun

            let target = output + matchStart
            var match = UnsafeRawPointer(target) - distance
            var done = 0
            if distance < 16 {
                var span = distance
                while span < 16 { span &*= 2 }
                done = min(span, matchLength)
                for index in 0..<done {
                    target[index] = match.load(fromByteOffset: index, as: UInt8.self)
                }
                match = UnsafeRawPointer(target) - span
            }
            while done < matchLength {
                copy16(from: match + done, to: target + done)
                done &+= 16
            }
            position = matchStart &+ matchLength
        }
        cursor = TokenCursor(
            position: position, literal: literal, extensionPosition: extensionPosition,
            distancePosition: distancePosition, tokenPosition: tokenPosition,
            recent: (recent0, recent1, recent2, recent3))
    }

    /// Copies a literal run of `count` bytes to `target`, which has `room` writable bytes.
    ///
    /// A short run with 16 writable bytes is one 16-byte copy; the bytes past the run are
    /// overwritten by what follows or lie beyond the reported size.
    @inline(__always)
    private static func copyLiterals(
        from source: UnsafeRawPointer, to target: UnsafeMutablePointer<UInt8>, count: Int, _ room: Int
    ) {
        if count <= 16, room >= 16 {
            copy16(from: source, to: target)
        } else {
            copyExactly(from: source, to: target, count: count)
        }
    }

    /// Writes `count` bytes at `target` from `distance` bytes back, as a byte-by-byte forward
    /// copy would; `room` is the writable space at `target`.
    ///
    /// A match at least 16 bytes back is copied in 16-byte steps when the last step fits in
    /// `room`; the bytes past `count` are overwritten by what follows or lie beyond the
    /// reported size. Any other match is copied exactly.
    @inline(__always)
    private static func copyMatch(to target: UnsafeMutablePointer<UInt8>, distance: Int, count: Int, _ room: Int) {
        if distance >= 16, room &- count >= 15 {
            let match = UnsafeRawPointer(target) - distance
            var done = 0
            repeat {
                copy16(from: match + done, to: target + done)
                done &+= 16
            } while done < count
        } else {
            copyMatchExactly(to: target, distance: distance, count: count)
        }
    }

    /// Copies a literal run too long, or too close to the end of the output, for one
    /// 16-byte copy.
    @inline(never)
    private static func copyExactly(from source: UnsafeRawPointer, to target: UnsafeMutablePointer<UInt8>, count: Int) {
        target.update(from: source.assumingMemoryBound(to: UInt8.self), count: count)
    }

    /// Writes exactly `count` bytes at `target` from `distance` bytes back, as a byte-by-byte
    /// forward copy would; overlapping copies repeat the pattern. Each pass copies the bytes
    /// already known, which doubles the repeating span.
    @inline(never)
    private static func copyMatchExactly(to target: UnsafeMutablePointer<UInt8>, distance: Int, count: Int) {
        let match = target - distance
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
