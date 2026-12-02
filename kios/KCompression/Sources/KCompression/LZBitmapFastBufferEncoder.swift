/// A byte-exact reimplementation of libcompression's buffer encoder for the
/// undocumented "LZBITMAP fast" format, `COMPRESSION_ALGORITHM` values `0x600`,
/// `0x601` and `0x602` (`_lzbitmap_fast_encode_buffer`, levels 0, 1 and 2).
///
/// The output is identical to `compression_encode_buffer` on macOS 27 for
/// every input and destination capacity, including the zero results of tight
/// capacities. See `LZBitmapFastBufferDecoder` for the stream format.
///
/// ## Algorithm
///
/// - The stream opens with a raw block of the first `min(8, count)` bytes,
///   so the decoder's initial distance of 8 is valid.
/// - While at least 144 source bytes remain (`position + 0x90 <= count`), the
///   next 128 bytes become one match block of 16 groups of 8 bytes. Before
///   each block the destination must have 164 (`0xa4`) bytes of room, or the
///   whole call returns 0.
/// - For each group the encoder compares its 8 bytes with the bytes at the
///   *current distance* (initially 8). An exact match costs nothing; a single
///   differing byte becomes a one-literal mask. Otherwise it consults a hash
///   table of 16-bit positions (hash `(le32 * 0x9e3779b1) >> shift`, all
///   entries initially 8) for candidate distances, updates the table, and
///   keeps the cheapest of the current distance (cost: literal count) and the
///   candidates (cost: literal count + 2), earlier ones winning ties; a
///   candidate that matches all 8 bytes is taken at once.
///   - Level 0: 13-bit hash of the aligned words at group offsets 0 and 4;
///     candidates in order offset 0, offset 4.
///   - Level 1: 13-bit hashes of all 8 offsets; candidates offset 4, 0.
///   - Level 2: 15-bit hashes of all 8 offsets; candidates offset 4, 0, 2.
///   A candidate distance is `(groupPosition + offset - table[hash]) mod 65536`;
///   one below 8 counts as all-literal.
/// - A block larger than 133 bytes is written as a raw block of the 128 bytes
///   instead, and the current distance reverts to its value before the block
///   (the hash table keeps its updates).
/// - The remaining bytes (fewer than 144) become one raw block, followed by the
///   end marker `ff ff 00 00 00`; each needs its full size in the destination,
///   or the result is 0. An empty source encodes to 0 bytes.
enum LZBitmapFastBufferEncoder {
    /// Encodes `count` bytes at `source` into at most `capacity` bytes at
    /// `destination`, returning the encoded size, or 0 when it does not fit.
    ///
    /// - Parameter level: The effort level: 0, 1 or 2 for algorithm values
    ///   `0x600`, `0x601` and `0x602`. Any other level returns 0.
    static func encode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int,
        level: Int
    ) -> Int {
        let sourceCount = UInt(bitPattern: count)
        guard sourceCount >> 32 == 0, sourceCount != 0, (0...2).contains(level) else { return 0 }
        var encoder = LZBitmapFastEncoderState(
            source: source,
            count: Int(sourceCount),
            destination: destination,
            capacity: Int(min(UInt(bitPattern: capacity), 0xffff_ffff)),
            level: level
        )
        return encoder.run()
    }
}

/// Up to three candidate distances for one group, in search order.
private struct LZBitmapFastCandidates {
    var distances: (Int, Int, Int)
    var count: Int

    subscript(index: Int) -> Int {
        switch index {
        case 0: distances.0
        case 1: distances.1
        default: distances.2
        }
    }
}

/// The encoding state for one call: buffers, cursors and the hash table.
private struct LZBitmapFastEncoderState {
    let source: UnsafePointer<UInt8>
    let count: Int
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    let level: Int
    var output = 0

    init(source: UnsafePointer<UInt8>, count: Int, destination: UnsafeMutablePointer<UInt8>, capacity: Int, level: Int) {
        self.source = source
        self.count = count
        self.destination = destination
        self.capacity = capacity
        self.level = level
    }

    /// Bytes of a block's header word, masks, distances and literals beyond
    /// which the block is stored raw.
    private static let maximumBlockSize = 0x85
    /// Room the encoder requires in the destination before each match block.
    private static let blockSlack = 0xa4
    /// Source bytes that must remain for another match block.
    private static let blockLookahead = 0x90

    mutating func run() -> Int {
        let first = min(count, 8)
        guard writeRaw(from: 0, length: first) else { return 0 }
        var position = first

        let shift: UInt32 = level == 2 ? 17 : 19
        let tableCount = level == 2 ? 32768 : 8192
        let table = UnsafeMutablePointer<UInt16>.allocate(capacity: tableCount)
        defer { table.deallocate() }
        table.initialize(repeating: 8, count: tableCount)
        let block = UnsafeMutablePointer<UInt8>.allocate(capacity: 4 + 16 + 32 + 128)
        block.initialize(repeating: 0, count: 4 + 16 + 32 + 128)
        defer { block.deallocate() }
        let hashes = UnsafeMutablePointer<UInt32>.allocate(capacity: 128)
        defer { hashes.deallocate() }

        var distance = 8
        while position + Self.blockLookahead <= count {
            guard output + Self.blockSlack <= capacity else { return 0 }
            let step = level == 0 ? 4 : 1
            for offset in stride(from: 0, to: 128, by: step) {
                hashes[offset] = (Self.load32(source + position + offset) &* 0x9e37_79b1) >> shift
            }
            if let (size, newDistance) = encodeBlock(
                at: position, distance: distance, table: table, hashes: hashes, into: block
            ), size <= Self.maximumBlockSize {
                (destination + output).update(from: block, count: size)
                output += size
                distance = newDistance
            } else {
                guard writeRaw(from: position, length: 128) else { return 0 }
            }
            position += 128
        }

        if position < count, !writeRaw(from: position, length: count - position) { return 0 }
        guard writeRaw(from: count, length: 0) else { return 0 }
        return output
    }

    /// Writes a raw block (`length` 0 is the end marker), or returns `false`
    /// when it does not fit.
    private mutating func writeRaw(from position: Int, length: Int) -> Bool {
        guard output + 5 + length <= capacity else { return false }
        let out = destination + output
        out[0] = 0xff
        out[1] = 0xff
        out[2] = UInt8(truncatingIfNeeded: length)
        out[3] = UInt8(truncatingIfNeeded: length >> 8)
        out[4] = 0
        (out + 5).update(from: source + position, count: length)
        output += 5 + length
        return true
    }

    /// Encodes the 128 bytes at `position` as a match block into `block`,
    /// returning its size and the current distance after it.
    private func encodeBlock(
        at position: Int,
        distance: Int,
        table: UnsafeMutablePointer<UInt16>,
        hashes: UnsafeMutablePointer<UInt32>,
        into block: UnsafeMutablePointer<UInt8>
    ) -> (size: Int, distance: Int)? {
        var current = distance
        var literalMasks: UInt32 = 0, distanceFlags: UInt32 = 0
        // Masks, distances and literals go to fixed regions of `block` (at
        // most 16, 16 and 128 entries) and are packed together at the end.
        let masks = block + 4, distances = block + 20, literals = block + 52
        var maskCount = 0, distanceCount = 0, literalCount = 0

        for group in 0..<16 {
            let groupPosition = position + 8 * group
            let bytes = source + groupPosition
            let hash = hashes + 8 * group
            let mask = Self.differenceMask(bytes, bytes - current)
            if mask == 0 { continue }
            var bestMask = mask, bestDistance = current
            if mask & (mask - 1) != 0 {
                let candidates = candidateDistances(groupPosition, hash: hash, table: table)
                var bestCost = mask.nonzeroBitCount
                var perfect = false
                for index in 0..<candidates.count {
                    let d = candidates[index] & 0xffff
                    let candidateMask = d < 8 ? 0xff : Self.differenceMask(bytes, bytes - d)
                    if candidateMask == 0 {
                        bestDistance = d
                        perfect = true
                        break
                    }
                    let cost = candidateMask.nonzeroBitCount + 2
                    if cost < bestCost {
                        bestCost = cost
                        bestMask = candidateMask
                        bestDistance = d
                    }
                }
                if bestDistance != current {
                    distanceFlags |= 1 << group
                    distances[2 * distanceCount] = UInt8(truncatingIfNeeded: bestDistance)
                    distances[2 * distanceCount + 1] = UInt8(truncatingIfNeeded: bestDistance >> 8)
                    distanceCount += 1
                    current = bestDistance
                }
                if perfect { continue }
            }
            literalMasks |= 1 << group
            masks[maskCount] = UInt8(truncatingIfNeeded: bestMask)
            maskCount += 1
            var remaining = bestMask
            while remaining != 0 {
                literals[literalCount] = bytes[remaining.trailingZeroBitCount]
                literalCount += 1
                remaining &= remaining - 1
            }
        }

        let size = 4 + maskCount + 2 * distanceCount + literalCount
        guard size <= Self.maximumBlockSize else { return nil }
        block[0] = UInt8(truncatingIfNeeded: literalMasks)
        block[1] = UInt8(truncatingIfNeeded: literalMasks >> 8)
        block[2] = UInt8(truncatingIfNeeded: distanceFlags)
        block[3] = UInt8(truncatingIfNeeded: distanceFlags >> 8)
        (block + 4 + maskCount).update(from: distances, count: 2 * distanceCount)
        (block + 4 + maskCount + 2 * distanceCount).update(from: literals, count: literalCount)
        return (size, current)
    }

    /// Reads the hash table for a group's candidates (before updating it),
    /// then records the group's positions, in Apple's store order.
    private func candidateDistances(
        _ groupPosition: Int,
        hash: UnsafeMutablePointer<UInt32>,
        table: UnsafeMutablePointer<UInt16>
    ) -> LZBitmapFastCandidates {
        func entry(_ offset: Int) -> Int { Int(table[Int(hash[offset])]) }
        func record(_ offset: Int) { table[Int(hash[offset])] = UInt16(truncatingIfNeeded: groupPosition + offset) }
        // Distances are taken modulo 65536 by the caller, so a wrapped
        // difference is fine; `&+ 65536` keeps them non-negative.
        func distance(_ offset: Int, _ stored: Int) -> Int { groupPosition + offset - stored + 65536 }

        if level == 0 {
            let at0 = entry(0), at4 = entry(4)
            record(4)
            record(0)
            return LZBitmapFastCandidates(distances: (distance(0, at0), distance(4, at4), 0), count: 2)
        }
        let at4 = entry(4), at0 = entry(0), at2 = entry(2)
        for offset in Self.storeOrder { record(offset) }
        return LZBitmapFastCandidates(distances: (distance(4, at4), distance(0, at0), distance(2, at2)), count: level == 2 ? 3 : 2)
    }

    /// Group offsets in the order Apple stores their positions (levels 1, 2);
    /// the last store wins when hashes collide.
    private static let storeOrder = [1, 2, 3, 5, 6, 7, 4, 0]

    /// Bit `j` is set where byte `j` of the 8 bytes at `a` and `b` differ.
    private static func differenceMask(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>) -> Int {
        let x = load64(a) ^ load64(b)
        let low7: UInt64 = 0x7f7f_7f7f_7f7f_7f7f
        let nonzero = (((x & low7) &+ low7) | x) & 0x8080_8080_8080_8080
        return Int(((nonzero >> 7) &* 0x0102_0408_1020_4080) >> 56)
    }

    private static func load32(_ p: UnsafePointer<UInt8>) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt32.self))
    }

    private static func load64(_ p: UnsafePointer<UInt8>) -> UInt64 {
        UInt64(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt64.self))
    }
}
