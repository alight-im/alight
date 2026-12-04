/// Failure while decoding a compressed LZMESH segment.
enum LZMeshDecodeError: Error {
    case malformed
}

/// The side bitstream of a compressed LZMESH segment: eight interleaved
/// least-significant-bit-first lanes sharing one byte region. The region ends
/// with a table of seven cumulative lane start offsets; its last byte holds
/// the table's entry width in its high five bits. Lane 0 starts at the region
/// start. Huffman-coded sub-streams and distance extra bits draw from the
/// lanes in turn, each consumer resuming where the previous one stopped.
struct LZMeshSideBitstream {
    private let base: UnsafePointer<UInt8>
    /// Bytes readable from `base`; reads past the region see the bytes that
    /// follow it, and zero past this count.
    private let readable: Int
    /// Bit length of the lane data, excluding the start table.
    let bitLimit: Int
    /// Next unread bit of each of the eight lanes, relative to `base`.
    private let positions: UnsafeMutablePointer<Int>
    /// The decoding table of the prefix code in use (see `buildTable`).
    private let table: UnsafeMutablePointer<UInt16>
    /// Code lengths of the 256 byte symbols, or of the eleven length values.
    private let lengths: UnsafeMutablePointer<UInt8>
    /// Code lengths of the byte symbols present, as decoded.
    private let packedLengths: UnsafeMutablePointer<UInt8>

    private static let tableOffset = 0
    private static let lengthsOffset = tableOffset + 2 << maximumCodeLength
    private static let packedLengthsOffset = lengthsOffset + 256
    private static let positionsOffset = packedLengthsOffset + 256
    /// Bytes of scratch memory a bitstream needs.
    static let scratchSize = positionsOffset + 8 * MemoryLayout<Int>.stride
    static let maximumCodeLength = 10

    /// Reads the lane table of the region `[start, end)` of `source`. `scratch` is
    /// `scratchSize` bytes aligned for `Int`, which the bitstream works in.
    init(
        source: UnsafePointer<UInt8>, count: Int, start: Int, end: Int, scratch: UnsafeMutableRawPointer
    ) throws(LZMeshDecodeError) {
        base = source + start
        readable = count - start
        table = (scratch + Self.tableOffset).bindMemory(to: UInt16.self, capacity: 1 << Self.maximumCodeLength)
        lengths = (scratch + Self.lengthsOffset).bindMemory(to: UInt8.self, capacity: 256)
        packedLengths = (scratch + Self.packedLengthsOffset).bindMemory(to: UInt8.self, capacity: 256)
        positions = (scratch + Self.positionsOffset).bindMemory(to: Int.self, capacity: 8)
        positions.update(repeating: 0, count: 8)
        let length = end - start
        guard length > 0 else {
            bitLimit = 0
            return
        }
        let width = Int(base[length - 1] >> 3)
        guard (1...23).contains(width) else { throw .malformed }
        let tableSize = max(4, (7 * width + 12) >> 3)
        let body = length - tableSize
        guard body > 0 else { throw .malformed }
        bitLimit = body * 8
        var tableBit = body * 8
        var total = 0
        for lane in 1..<8 {
            total += Self.bits(base, readable, at: tableBit, count: width)
            guard total <= body else { throw .malformed }
            positions[lane] = total * 8
            tableBit += width
        }
    }

    /// Fails when any lane has read past the lane data.
    func checkBounds() throws(LZMeshDecodeError) {
        for lane in 0..<8 where positions[lane] > bitLimit {
            throw .malformed
        }
    }

    /// Reads and consumes the next `count` bits (at most 32) of `lane`.
    private func read(lane: Int, count: Int) -> Int {
        let value = Self.bits(base, readable, at: positions[lane], count: count)
        positions[lane] += count
        return value
    }

    /// The furthest of the eight lane positions.
    @inline(__always)
    private static func furthest(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int)
        -> Int
    {
        max(max(max(a, b), max(c, d)), max(max(e, f), max(g, h)))
    }

    @inline(__always)
    private static func bits(_ base: UnsafePointer<UInt8>, _ readable: Int, at bit: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let byte = bit >> 3
        var word: UInt64
        if byte + 8 <= readable {
            word = UInt64(littleEndian: UnsafeRawPointer(base + byte).loadUnaligned(as: UInt64.self))
        } else {
            word = 0
            var index = 0
            while index < 8, byte + index < readable {
                word |= UInt64(base[byte + index]) << (8 * index)
                index += 1
            }
        }
        return Int(truncatingIfNeeded: (word >> UInt64(bit & 7)) & ((1 << UInt64(count)) - 1))
    }
}

extension LZMeshSideBitstream {
    /// Builds the decoding table of a canonical prefix code read least-significant bit
    /// first from the first `count` entries of `lengths`, and returns its longest code
    /// length. Symbols are ordered by code length and then by value, codes are assigned in
    /// that order, and the code must be complete. Lengths run from 1 to 10; a length of 0
    /// leaves the symbol out.
    ///
    /// The table is indexed by the next stream bits, as many as the longest code:
    /// symbol << 8 | length.
    private func buildTable(count: Int) throws(LZMeshDecodeError) -> Int {
        // counts.n is the number of codes of length n + 1; next.n is the first unassigned
        // code of that length, as a 16-bit fraction.
        var counts: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var next = counts
        var longest = 0
        var malformed = false
        let lengths = lengths
        let table = table
        withUnsafeMutableBytes(of: &counts) { counts in
            for symbol in 0..<count {
                let length = Int(lengths[symbol])
                guard length <= Self.maximumCodeLength else {
                    malformed = true
                    return
                }
                guard length != 0 else { continue }
                counts.storeBytes(
                    of: counts.load(fromByteOffset: (length - 1) * MemoryLayout<Int>.stride, as: Int.self) + 1,
                    toByteOffset: (length - 1) * MemoryLayout<Int>.stride, as: Int.self)
                longest = max(longest, length)
            }
        }
        guard !malformed, longest != 0 else { throw .malformed }
        var code = 0
        withUnsafeBytes(of: &counts) { counts in
            withUnsafeMutableBytes(of: &next) { next in
                for length in 1...longest {
                    let offset = (length - 1) * MemoryLayout<Int>.stride
                    next.storeBytes(of: code, toByteOffset: offset, as: Int.self)
                    code += counts.load(fromByteOffset: offset, as: Int.self) << (16 - length)
                }
            }
        }
        guard code == 1 << 16 else { throw .malformed }
        let size = 1 << longest
        withUnsafeMutableBytes(of: &next) { next in
            for symbol in 0..<count where lengths[symbol] != 0 {
                let length = Int(lengths[symbol])
                let offset = (length - 1) * MemoryLayout<Int>.stride
                let fraction = next.load(fromByteOffset: offset, as: Int.self)
                next.storeBytes(of: fraction + 1 << (16 - length), toByteOffset: offset, as: Int.self)
                // The stream carries a code's bits first to last, so the table index holds
                // them reversed.
                var value = fraction >> (16 - length)
                var reversed = 0
                for _ in 0..<length {
                    reversed = reversed << 1 | value & 1
                    value >>= 1
                }
                let entry = UInt16(symbol << 8 | length)
                var slot = reversed
                while slot < size {
                    table[slot] = entry
                    slot += 1 << length
                }
            }
        }
        return longest
    }

    /// Turns `count` distance codes at `codes` into 32-bit little-endian distance values at
    /// `values`. A code's high five bits are a count n of extra bits and its low three bits b;
    /// code i takes its extra bits from lane i mod 8, and its value is
    /// `((8 | b) << n) + 8 * extra - 7` in 32-bit wrapping arithmetic.
    func expandDistanceCodes(_ codes: UnsafeRawPointer, count: Int, into values: UnsafeMutableRawPointer) {
        let base = base
        let readable = readable
        let positions = positions
        @inline(__always) func store(_ code: UInt8, _ extra: UInt32, at index: Int) {
            let extraBits = UInt32(code >> 3)
            let leading = (UInt32(8) << extraBits) | UInt32(code & 7)
            values.storeBytes(
                of: (leading &+ (extra << 3) &- 7).littleEndian, toByteOffset: 4 * index, as: UInt32.self)
        }
        // A code's extra bits, 31 at most, lie in the eight bytes at its lane's position, so
        // eight codes, one per lane, expand side by side while every lane's eight bytes lie
        // inside the readable bytes.
        var index = 0
        var (p0, p1, p2, p3) = (positions[0], positions[1], positions[2], positions[3])
        var (p4, p5, p6, p7) = (positions[4], positions[5], positions[6], positions[7])
        @inline(__always) func expand(_ position: inout Int, at index: Int) {
            let code = codes.load(fromByteOffset: index, as: UInt8.self)
            let extraBits = code >> 3
            let word = UInt64(littleEndian: UnsafeRawPointer(base + position >> 3).loadUnaligned(as: UInt64.self))
            let extra = UInt32(truncatingIfNeeded: word >> UInt64(position & 7)) & ((1 << UInt32(extraBits)) &- 1)
            position += Int(extraBits)
            store(code, extra, at: index)
        }
        while count - index >= 8, Self.furthest(p0, p1, p2, p3, p4, p5, p6, p7) >> 3 + 8 <= readable {
            expand(&p0, at: index)
            expand(&p1, at: index + 1)
            expand(&p2, at: index + 2)
            expand(&p3, at: index + 3)
            expand(&p4, at: index + 4)
            expand(&p5, at: index + 5)
            expand(&p6, at: index + 6)
            expand(&p7, at: index + 7)
            index += 8
        }
        (positions[0], positions[1], positions[2], positions[3]) = (p0, p1, p2, p3)
        (positions[4], positions[5], positions[6], positions[7]) = (p4, p5, p6, p7)
        while index < count {
            let code = codes.load(fromByteOffset: index, as: UInt8.self)
            let extraBits = Int(code >> 3)
            let lane = index & 7
            let bit = positions[lane]
            store(code, UInt32(truncatingIfNeeded: Self.bits(base, readable, at: bit, count: extraBits)), at: index)
            positions[lane] = bit + extraBits
            index += 1
        }
    }

    /// Decodes one Huffman-coded sub-stream of `count` bytes into `output`. Lane 0 carries
    /// eleven 3-bit lengths for a code over the length values 0 through 10,
    /// then a 32-bit mask whose bit g marks byte symbols 8g through 8g + 7 as
    /// present; the present symbols' lengths follow in that code, then the
    /// payload in the code those lengths define.
    func decodeHuffmanStream(count: Int, into output: UnsafeMutablePointer<UInt8>) throws(LZMeshDecodeError) {
        try checkBounds()
        for value in 0...Self.maximumCodeLength {
            lengths[value] = UInt8(read(lane: 0, count: 3))
        }
        let mask = UInt32(truncatingIfNeeded: read(lane: 0, count: 32))
        guard mask != 0 else { throw .malformed }
        let lengthWidth = try buildTable(count: Self.maximumCodeLength + 1)
        decodeSymbols(mask.nonzeroBitCount * 8, width: lengthWidth, into: packedLengths)
        lengths.update(repeating: 0, count: 256)
        var packed = 0
        for group in 0..<32 where mask >> group & 1 != 0 {
            (lengths + group * 8).update(from: packedLengths + packed, count: 8)
            packed += 8
        }
        let width = try buildTable(count: 256)
        decodeSymbols(count, width: width, into: output)
    }

    /// Decodes `count` symbols of the code in `table`, whose longest code is `width` bits;
    /// symbol i comes from lane i mod 8. A lane that runs past the readable bytes reads zero
    /// bits.
    private func decodeSymbols(_ count: Int, width: Int, into output: UnsafeMutablePointer<UInt8>) {
        let base = base
        let readable = readable
        let positions = positions
        let table = table
        let mask = (1 << width) - 1
        // The lanes are independent, so eight symbols, one per lane, decode side by side,
        // and a lane's next few symbols come from one eight-byte window: after dropping the
        // bits before the lane's position at least 57 remain, enough for `symbolsPerWindow`
        // codes of `width` bits. A round takes that many symbols from every lane, as long as
        // every lane's window lies inside the readable bytes.
        let symbolsPerWindow = 56 / width
        let round = 8 * symbolsPerWindow
        var decoded = 0
        var (p0, p1, p2, p3) = (positions[0], positions[1], positions[2], positions[3])
        var (p4, p5, p6, p7) = (positions[4], positions[5], positions[6], positions[7])
        @inline(__always) func window(_ bit: Int) -> UInt64 {
            UInt64(littleEndian: UnsafeRawPointer(base + bit >> 3).loadUnaligned(as: UInt64.self)) >> UInt64(bit & 7)
        }
        @inline(__always) func symbol(_ window: inout UInt64, _ position: inout Int, at index: Int) {
            let entry = table[Int(truncatingIfNeeded: window) & mask]
            let length = Int(entry & 0xff)
            window >>= UInt64(length)
            position += length
            output[index] = UInt8(entry >> 8)
        }
        while count - decoded >= round, Self.furthest(p0, p1, p2, p3, p4, p5, p6, p7) >> 3 + 8 <= readable {
            var (w0, w1, w2, w3) = (window(p0), window(p1), window(p2), window(p3))
            var (w4, w5, w6, w7) = (window(p4), window(p5), window(p6), window(p7))
            var index = decoded
            for _ in 0..<symbolsPerWindow {
                symbol(&w0, &p0, at: index)
                symbol(&w1, &p1, at: index + 1)
                symbol(&w2, &p2, at: index + 2)
                symbol(&w3, &p3, at: index + 3)
                symbol(&w4, &p4, at: index + 4)
                symbol(&w5, &p5, at: index + 5)
                symbol(&w6, &p6, at: index + 6)
                symbol(&w7, &p7, at: index + 7)
                index += 8
            }
            decoded += round
        }
        (positions[0], positions[1], positions[2], positions[3]) = (p0, p1, p2, p3)
        (positions[4], positions[5], positions[6], positions[7]) = (p4, p5, p6, p7)
        for index in decoded..<count {
            let lane = index & 7
            let bit = positions[lane]
            let entry = table[Self.bits(base, readable, at: bit, count: width)]
            positions[lane] = bit + Int(entry & 0xff)
            output[index] = UInt8(entry >> 8)
        }
    }
}
