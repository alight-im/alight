/// A decoder for libcompression's LZX buffer format (algorithm value `0x407`),
/// reproducing `compression_decode_buffer(dst, dst_size, src, src_size, nil, 0x407)`
/// exactly: same return value, same bytes in `destination[0 ..< result]`.
///
/// ## Format
///
/// The stream is LZX as used by WIM archives:
///
/// - **Chunking is driven by the destination capacity.** The output is cut into
///   `ceil(capacity / 32768)` chunks of 32 KiB (the last one shorter). The
///   source starts with `chunks - 1` little-endian `UInt32` values; entry `i`
///   is the end of chunk `i`'s compressed bytes, measured from the end of the
///   table. The last chunk runs to the end of the source.
/// - **A chunk whose compressed size equals the bytes still owed to it is raw**:
///   it is copied verbatim and gets no E8 translation. The test is repeated
///   before every block of the chunk.
/// - Otherwise a chunk is a sequence of LZX blocks that must decode exactly the
///   chunk's size. Every chunk starts with fresh state: R0 = R1 = R2 = 1, all
///   code lengths zero. Matches are positioned on the whole output, so they may
///   reach back into earlier chunks.
/// - Bits are read most-significant first from 16-bit little-endian words.
/// - Block header: 3-bit type (1 verbatim, 2 aligned offset, 3 uncompressed),
///   then 1 bit: `1` means "the rest of the chunk", `0` is followed by a 16-bit
///   size that must not exceed 32768 or the rest of the chunk.
/// - Verbatim / aligned blocks: (aligned only: eight 3-bit aligned code lengths),
///   then the main tree's lengths 0..<256 and 256..<496 and the length tree's
///   249 lengths, each run with its own 20-symbol pretree (twenty 4-bit lengths;
///   symbols 0...16 are deltas `(old - sym) mod 17`, 17 = 4 + 4 bits zeros,
///   18 = 20 + 5 bits zeros, 19 = 4 + 1 bit copies of one delta symbol).
///   Main symbols < 256 are literals; others encode
///   `slot = (sym - 256) >> 3` and a length header `sym & 7` (7 reads a length
///   symbol, length = symbol + 9; otherwise length = header + 2). Slots 0, 1, 2
///   are the repeat offsets R0, R1, R2 (1 and 2 swap with R0); slot `s >= 3`
///   adds a footer to its base and subtracts 2. In aligned blocks, slots 8...29
///   take the low 3 footer bits from the aligned tree.
/// - Uncompressed block: discard bits to a 16-bit boundary (16 bits if already
///   aligned), then R0, R1, R2 as `UInt32`, the bytes, and one pad byte when the
///   size is odd and the chunk has bytes left.
/// - After each non-raw chunk of at least 11 bytes, E8 call targets are
///   translated back with a fixed translation size of 12 000 000, relative to
///   the chunk's start.
///
/// ## Rules
///
/// - The result is either the full `capacity` (every chunk decoded exactly) or
///   0 (any error). No partial results are ever returned.
/// - A capacity of 0, a source no longer than the chunk table, a chunk end past
///   the source, a bad block type or size, an incomplete Huffman code (except an
///   all-zero one, which decodes nothing), a match longer than its block or
///   reaching before the output, and running out of bits all return 0.
/// - An incomplete aligned code is ignored by Apple: the previous aligned table
///   of the chunk stays in use (zero table at chunk start: every read fails).
///   An incomplete pretree likewise leaves an empty table, so its first read fails.
/// - Apple's decoder can read past the source when the chunk table is
///   inconsistent (a decreasing entry, or a last chunk starting past the end):
///   its result then depends on memory outside the buffer. This port returns 0
///   in those cases instead of reading out of bounds.
enum LZXBufferDecoder {
    /// Decodes `count` bytes at `source` into `destination` (room for `capacity`
    /// bytes) and returns the number of bytes produced, or 0 on failure.
    static func decode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        decodeReportingReadsOutsideSource(source, count: count, into: destination, capacity: capacity).size
    }

    /// `decode`, also reporting whether an inconsistent chunk table sent the decoder past the end
    /// of the source, where the platform reads memory the input does not determine.
    static func decodeReportingReadsOutsideSource(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> (size: Int, readOutsideSource: Bool) {
        guard count >= 0, capacity >= 0 else { return (0, false) }
        var decoder = Decoder(source: source, sourceCount: count, destination: destination, capacity: capacity)
        do {
            return (try decoder.run(), false)
        } catch .readOutsideSource {
            return (0, true)
        } catch {
            return (0, false)
        }
    }
}

// MARK: - Constants

private enum Constants {
    static let chunkSize = 0x8000
    static let mainSymbolCount = 496
    static let lengthSymbolCount = 249
    static let alignedSymbolCount = 8
    static let pretreeSymbolCount = 20
    static let e8TranslationSize: Int32 = 12_000_000
    /// The lookup entry Apple fills an all-zero code with (`memset_pattern16`):
    /// symbol 2047 and length 0, so every read from it fails.
    static let emptyCodeEntry: UInt16 = 0xffe0
    static let footerBits: [Int] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]
    static let slotBase: [UInt32] = [
        0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768,
        1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384, 24576,
    ]
}

private enum LZXDecodingError: Error {
    case invalidData
    case readOutsideSource
}

// MARK: - Bit reader

/// Reads bits most-significant first from 16-bit little-endian words, keeping
/// up to 64 bits buffered exactly like Apple's reader (refills while 48 or fewer
/// bits are buffered and a whole word is left before `end`).
private struct BitReader {
    let source: UnsafePointer<UInt8>
    let sourceCount: Int
    var position = 0
    var end = 0
    var buffer: UInt64 = 0
    var bufferedBits = 0

    mutating func reset(position: Int, end: Int) {
        self.position = position
        self.end = end
        clearBuffer()
    }

    mutating func clearBuffer() {
        buffer = 0
        bufferedBits = 0
    }

    mutating func refill() throws(LZXDecodingError) {
        while bufferedBits <= 48, position + 2 <= end {
            guard position + 2 <= sourceCount else { throw .readOutsideSource }
            let word = UInt64(source[position]) | UInt64(source[position + 1]) << 8
            buffer |= word << UInt64(48 - bufferedBits)
            position += 2
            bufferedBits += 16
        }
    }

    /// The top `count` (1...16) bits.
    mutating func read(_ count: Int) throws(LZXDecodingError) -> UInt32 {
        try refill()
        guard bufferedBits >= count else { throw .invalidData }
        let value = UInt32(truncatingIfNeeded: buffer >> UInt64(64 - count))
        consume(count)
        return value
    }

    mutating func consume(_ count: Int) {
        buffer <<= UInt64(count)
        bufferedBits -= count
    }

    func littleEndianUInt32(at offset: Int) throws(LZXDecodingError) -> UInt32 {
        guard offset + 4 <= sourceCount else { throw .readOutsideSource }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(source[offset + $1]) << UInt32(8 * $1) }
    }
}

extension BitReader {
    /// Reads a fresh pretree, then applies its coded deltas to `lengths[range]`.
    mutating func readLengthDeltas(
        into lengths: inout [UInt8], range: Range<Int>, pretree: inout HuffmanTable
    ) throws(LZXDecodingError) {
        pretree.reset()
        for symbol in 0..<Constants.pretreeSymbolCount {
            pretree.lengths[symbol] = UInt8(try read(4))
        }
        _ = pretree.rebuildLookup()  // An incomplete pretree keeps an all-zero table: reads fail.

        func applyDelta(_ old: UInt8, _ symbol: Int) -> UInt8 {
            let value = Int(old) < symbol ? Int(old) + 17 : Int(old)
            return UInt8(value - symbol)
        }

        var index = range.lowerBound
        while index < range.upperBound {
            let symbol = try pretree.decodeSymbol(&self)
            switch symbol {
            case 0...16:
                lengths[index] = applyDelta(lengths[index], symbol)
                index += 1
            case 17, 18:
                let run = symbol == 17 ? 4 + Int(try read(4)) : 20 + Int(try read(5))
                guard index + run <= range.upperBound else { throw .invalidData }
                for i in index..<(index + run) { lengths[i] = 0 }
                index += run
            default:  // 19: the pretree has 20 symbols
                let run = 4 + Int(try read(1))
                guard index + run <= range.upperBound else { throw .invalidData }
                let deltaSymbol = try pretree.decodeSymbol(&self)
                guard deltaSymbol < 17 else { throw .invalidData }
                let value = applyDelta(lengths[index], deltaSymbol)
                for i in index..<(index + run) { lengths[i] = value }
                index += run
            }
        }
    }

}

// MARK: - Huffman tables

/// Code lengths plus a 16-bit direct lookup table of `symbol << 5 | length`.
private struct HuffmanTable {
    let symbolCount: Int
    var lengths: [UInt8]
    var lookup: [UInt16]

    init(symbolCount: Int) {
        self.symbolCount = symbolCount
        lengths = [UInt8](repeating: 0, count: symbolCount)
        lookup = [UInt16](repeating: 0, count: 1 << 16)
    }

    mutating func reset() {
        for index in lengths.indices { lengths[index] = 0 }
        for index in lookup.indices { lookup[index] = 0 }
    }

    /// Rebuilds `lookup` from `lengths`. Returns `false` (leaving `lookup`
    /// untouched) unless the code is complete; an all-zero code fills the
    /// table with an entry that never decodes.
    mutating func rebuildLookup() -> Bool {
        var lengthCounts = [UInt32](repeating: 0, count: 17)
        var maximumLength: UInt8 = 0
        for length in lengths {
            maximumLength = max(maximumLength, length)
            lengthCounts[Int(length)] += 1
        }
        if maximumLength == 0 {
            for index in lookup.indices { lookup[index] = Constants.emptyCodeEntry }
            return true
        }
        var nextCode = [UInt32](repeating: 0, count: 17)
        var code: UInt32 = 0
        for length in 1...16 {
            nextCode[length] = code << 1
            code = lengthCounts[length] &+ (code << 1)
        }
        guard code == 0x10000 else { return false }
        var leftAlignedCodes = [UInt16](repeating: 0, count: symbolCount)
        for (symbol, length) in lengths.enumerated() where length != 0 {
            let assigned = nextCode[Int(length)]
            nextCode[Int(length)] += 1
            guard assigned >> UInt32(length) == 0 else { return false }
            leftAlignedCodes[symbol] = UInt16(truncatingIfNeeded: assigned << UInt32(16 - Int(length)))
        }
        for index in lookup.indices { lookup[index] = 0 }
        for (symbol, length) in lengths.enumerated() where length != 0 {
            let entry = UInt16(symbol << 5 | Int(length))
            let first = Int(leftAlignedCodes[symbol])
            for index in first..<(first + 1 << (16 - Int(length))) { lookup[index] = entry }
        }
        return true
    }

    func decodeSymbol(_ reader: inout BitReader) throws(LZXDecodingError) -> Int {
        try reader.refill()
        let entry = lookup[Int(reader.buffer >> 48)]
        let symbol = Int(entry >> 5)
        let length = Int(entry & 31)
        guard symbol < symbolCount, length != 0, reader.bufferedBits >= length else { throw .invalidData }
        reader.consume(length)
        return symbol
    }
}

// MARK: - Decoder

private struct Decoder {
    var reader: BitReader
    let destination: UnsafeMutablePointer<UInt8>
    let capacity: Int
    var mainTable = HuffmanTable(symbolCount: Constants.mainSymbolCount)
    var lengthTable = HuffmanTable(symbolCount: Constants.lengthSymbolCount)
    var alignedTable = HuffmanTable(symbolCount: Constants.alignedSymbolCount)
    var pretree = HuffmanTable(symbolCount: Constants.pretreeSymbolCount)
    var repeatOffsets: (UInt32, UInt32, UInt32) = (1, 1, 1)

    init(source: UnsafePointer<UInt8>, sourceCount: Int, destination: UnsafeMutablePointer<UInt8>, capacity: Int) {
        reader = BitReader(source: source, sourceCount: sourceCount)
        self.destination = destination
        self.capacity = capacity
    }

    private enum BlockKind {
        case verbatim, aligned, uncompressed, rawChunk
    }

    mutating func run() throws(LZXDecodingError) -> Int {
        let chunkCount = UInt32(truncatingIfNeeded: (UInt64(capacity) &+ 0x7fff) >> 15)
        guard chunkCount != 0 else { return 0 }
        let tableSize = (chunkCount << 2) &- 4
        let sourceCount = reader.sourceCount
        guard sourceCount > Int(tableSize) else { return 0 }
        var chunkStart = 0
        var output = 0
        for chunk in 0..<chunkCount {
            let previousEnd = chunk == 0 ? 0 : try reader.littleEndianUInt32(at: Int(chunk - 1) * 4)
            let start = previousEnd &+ tableSize
            let compressedCount: UInt32
            if chunk + 1 == chunkCount {
                compressedCount = UInt32(truncatingIfNeeded: sourceCount) &- start
            } else {
                compressedCount = try reader.littleEndianUInt32(at: Int(chunk) * 4) &- previousEnd
            }
            guard sourceCount >= Int(compressedCount &+ start) else { return 0 }
            output = try decodeChunk(
                startingAt: chunkStart, compressedStart: Int(start), compressedCount: compressedCount)
            chunkStart = output
        }
        return output
    }

    /// Decodes one chunk and returns the output position after it.
    private mutating func decodeChunk(
        startingAt chunkStart: Int, compressedStart: Int, compressedCount: UInt32
    ) throws(LZXDecodingError) -> Int {
        reader.reset(position: compressedStart, end: compressedStart + Int(compressedCount))
        mainTable.reset()
        lengthTable.reset()
        alignedTable.reset()
        pretree.reset()
        repeatOffsets = (1, 1, 1)
        var remaining = chunkStart + Constants.chunkSize > capacity
            ? UInt32(truncatingIfNeeded: capacity - chunkStart) : UInt32(Constants.chunkSize)
        var output = chunkStart
        var isRaw = false
        while remaining != 0 {
            let kind: BlockKind
            let size: UInt32
            if compressedCount == remaining {
                isRaw = true
                kind = .rawChunk
                size = remaining
            } else {
                switch try reader.read(3) {
                case 1: kind = .verbatim
                case 2: kind = .aligned
                case 3: kind = .uncompressed
                default: throw .invalidData
                }
                if try reader.read(1) == 1 {
                    size = remaining
                } else {
                    size = try reader.read(16)
                    guard size <= 0x8000 else { throw .invalidData }
                }
            }
            guard size <= remaining, output + Int(size) <= capacity else { throw .invalidData }
            switch kind {
            case .rawChunk:
                try copyRawChunk(count: Int(size), to: output)
            case .uncompressed:
                try copyUncompressedBlock(count: Int(size), to: output)
            case .verbatim, .aligned:
                if size != 0 {
                    try decodeCompressedBlock(count: Int(size), to: output, aligned: kind == .aligned)
                }
            }
            output += Int(size)
            remaining -= size
        }
        if !isRaw {
            undoE8Translation(from: chunkStart, count: Int32(truncatingIfNeeded: output - chunkStart))
        }
        return output
    }

    private mutating func copyRawChunk(count: Int, to output: Int) throws(LZXDecodingError) {
        guard reader.bufferedBits & 7 == 0 else { throw .invalidData }
        reader.position -= reader.bufferedBits >> 3
        reader.clearBuffer()
        guard reader.position + count <= reader.end else { throw .invalidData }
        try copySource(count: count, to: output)
    }

    private mutating func copyUncompressedBlock(count: Int, to output: Int) throws(LZXDecodingError) {
        let padding = reader.bufferedBits & 15 == 0 ? 16 : reader.bufferedBits & 15
        try reader.refill()
        let unread = reader.bufferedBits - padding
        guard unread >= 0, unread & 7 == 0 else { throw .invalidData }
        reader.position -= unread >> 3
        reader.clearBuffer()
        guard reader.position + 12 <= reader.end else { throw .invalidData }
        repeatOffsets = (
            try reader.littleEndianUInt32(at: reader.position),
            try reader.littleEndianUInt32(at: reader.position + 4),
            try reader.littleEndianUInt32(at: reader.position + 8)
        )
        reader.position += 12
        guard reader.position + count <= reader.end else { throw .invalidData }
        try copySource(count: count, to: output)
        if count & 1 == 1, reader.position != reader.end {
            reader.position += 1
        }
    }

    private mutating func copySource(count: Int, to output: Int) throws(LZXDecodingError) {
        guard reader.position + count <= reader.sourceCount else { throw .readOutsideSource }
        (destination + output).update(from: reader.source + reader.position, count: count)
        reader.position += count
    }

    private mutating func decodeCompressedBlock(count: Int, to start: Int, aligned: Bool) throws(LZXDecodingError) {
        if aligned {
            for symbol in 0..<Constants.alignedSymbolCount {
                alignedTable.lengths[symbol] = UInt8(try reader.read(3))
            }
            _ = alignedTable.rebuildLookup()  // Apple ignores an incomplete aligned code.
        }
        try reader.readLengthDeltas(into: &mainTable.lengths, range: 0..<256, pretree: &pretree)
        try reader.readLengthDeltas(
            into: &mainTable.lengths, range: 256..<Constants.mainSymbolCount, pretree: &pretree)
        guard mainTable.rebuildLookup() else { throw .invalidData }
        try reader.readLengthDeltas(
            into: &lengthTable.lengths, range: 0..<Constants.lengthSymbolCount, pretree: &pretree)
        guard lengthTable.rebuildLookup() else { throw .invalidData }

        var left = count
        var position = start
        repeat {
            let symbol = try mainTable.decodeSymbol(&reader)
            if symbol < 256 {
                destination[position] = UInt8(symbol)
                position += 1
                left -= 1
                continue
            }
            let lengthHeader = symbol & 7
            let matchLength = lengthHeader == 7 ? try lengthTable.decodeSymbol(&reader) + 9 : lengthHeader + 2
            guard matchLength <= left else { throw .invalidData }
            left -= matchLength
            let offset = try matchOffset(slot: (symbol - 256) >> 3, aligned: aligned)
            guard offset != 0, position >= Int(offset) else { throw .invalidData }
            let distance = Int(offset)
            for _ in 0..<matchLength {
                destination[position] = destination[position - distance]
                position += 1
            }
        } while left != 0
    }

    /// Resolves a position slot to a match offset and updates R0...R2.
    private mutating func matchOffset(slot: Int, aligned: Bool) throws(LZXDecodingError) -> UInt32 {
        switch slot {
        case 0:
            return repeatOffsets.0
        case 1:
            swap(&repeatOffsets.0, &repeatOffsets.1)
            return repeatOffsets.0
        case 2:
            swap(&repeatOffsets.0, &repeatOffsets.2)
            return repeatOffsets.0
        default:
            let footerBits = Constants.footerBits[slot]
            var offset = Constants.slotBase[slot] &- 2
            if aligned, slot >= 8 {
                if footerBits > 3 {
                    offset &+= try reader.read(footerBits - 3) << 3
                }
                offset &+= UInt32(try alignedTable.decodeSymbol(&reader))
            } else if footerBits > 0 {
                offset &+= try reader.read(footerBits)
            }
            repeatOffsets = (offset, repeatOffsets.0, repeatOffsets.1)
            return offset
        }
    }

    /// Reverses the E8 call translation over one decoded chunk.
    private func undoE8Translation(from chunkStart: Int, count: Int32) {
        guard count >= 11 else { return }
        let bytes = destination + chunkStart
        var index: Int32 = 0
        while index &+ 10 < count {
            guard bytes[Int(index)] == 0xe8 else {
                index += 1
                continue
            }
            let at = Int(index) + 1
            let value = Int32(bitPattern: (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << UInt32(8 * $1) })
            if value >= -index, value < Constants.e8TranslationSize {
                let translated = value &+ (value < 0 ? Constants.e8TranslationSize : -index)
                let pattern = UInt32(bitPattern: translated)
                for byte in 0..<4 { bytes[at + byte] = UInt8(truncatingIfNeeded: pattern >> UInt32(8 * byte)) }
            }
            index += 5
        }
    }
}
