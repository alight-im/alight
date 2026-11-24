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
    /// Next unread bit of each lane, relative to `base`.
    private(set) var positions: [Int]

    /// Reads the lane table of the region `[start, end)` of `source`.
    init(source: UnsafePointer<UInt8>, count: Int, start: Int, end: Int) throws(LZMeshDecodeError) {
        base = source + start
        readable = count - start
        positions = [Int](repeating: 0, count: 8)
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
        for position in positions where position > bitLimit {
            throw .malformed
        }
    }

    /// Returns the next `count` bits (at most 32) of `lane` without consuming them.
    func peek(lane: Int, count: Int) -> Int {
        Self.bits(base, readable, at: positions[lane], count: count)
    }

    /// Consumes `count` bits of `lane`.
    mutating func skip(lane: Int, count: Int) {
        positions[lane] += count
    }

    /// Reads and consumes the next `count` bits (at most 32) of `lane`.
    mutating func read(lane: Int, count: Int) -> Int {
        let value = peek(lane: lane, count: count)
        positions[lane] += count
        return value
    }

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

/// A canonical prefix code read least-significant bit first: symbols are
/// ordered by code length and then by value, codes are assigned in that
/// order, and the code must be complete. Lengths run from 1 to 10.
struct LZMeshHuffmanCode {
    let maxLength: Int
    /// Indexed by the next `maxLength` stream bits: symbol << 8 | length.
    fileprivate let table: [UInt16]

    init(lengths: [UInt8]) throws(LZMeshDecodeError) {
        var counts = [Int](repeating: 0, count: 11)
        for length in lengths {
            guard length <= 10 else { throw .malformed }
            counts[Int(length)] += 1
        }
        guard let longest = (1...10).last(where: { counts[$0] > 0 }) else { throw .malformed }
        maxLength = longest
        var table = [UInt16](repeating: 0, count: 1 << longest)
        var code = 0
        for length in 1...longest where counts[length] > 0 {
            for (symbol, symbolLength) in lengths.enumerated() where Int(symbolLength) == length {
                var reversed = 0
                var value = code >> (16 - length)
                for _ in 0..<length {
                    reversed = reversed << 1 | value & 1
                    value >>= 1
                }
                let entry = UInt16(symbol << 8 | length)
                var slot = reversed
                while slot < table.count {
                    table[slot] = entry
                    slot += 1 << length
                }
                code += 1 << (16 - length)
            }
        }
        guard code == 1 << 16 else { throw .malformed }
        self.table = table
    }
}

extension LZMeshSideBitstream {
    /// Decodes one Huffman-coded sub-stream of `count` bytes. Lane 0 carries
    /// eleven 3-bit lengths for a code over the length values 0 through 10,
    /// then a 32-bit mask whose bit g marks byte symbols 8g through 8g + 7 as
    /// present; the present symbols' lengths follow in that code, then the
    /// payload in the code those lengths define.
    mutating func decodeHuffmanStream(count: Int) throws(LZMeshDecodeError) -> [UInt8] {
        try checkBounds()
        let lengthCodeLengths = (0..<11).map { _ in UInt8(read(lane: 0, count: 3)) }
        let mask = read(lane: 0, count: 32)
        guard mask != 0 else { throw .malformed }
        let groups = (0..<32).filter { mask >> $0 & 1 != 0 }
        let lengthCode = try LZMeshHuffmanCode(lengths: lengthCodeLengths)
        let packed = decodeSymbols(groups.count * 8, with: lengthCode)
        var lengths = [UInt8](repeating: 0, count: 256)
        for (index, group) in groups.enumerated() {
            for offset in 0..<8 {
                lengths[group * 8 + offset] = packed[index * 8 + offset]
            }
        }
        let code = try LZMeshHuffmanCode(lengths: lengths)
        return decodeSymbols(count, with: code)
    }

    /// Decodes `count` symbols of `code`; symbol i comes from lane i mod 8. A lane that runs past
    /// the readable bytes reads zero bits.
    private mutating func decodeSymbols(_ count: Int, with code: LZMeshHuffmanCode) -> [UInt8] {
        let base = base
        let readable = readable
        let width = code.maxLength
        let mask = (1 << width) - 1
        return code.table.withUnsafeBufferPointer { table in
            positions.withUnsafeMutableBufferPointer { positions in
                [UInt8](unsafeUninitializedCapacity: count) { output, initialized in
                    for index in 0..<count {
                        let lane = index & 7
                        let bit = positions[lane]
                        let byte = bit >> 3
                        let window: Int
                        if byte + 8 <= readable {
                            let word = UInt64(littleEndian: UnsafeRawPointer(base + byte).loadUnaligned(as: UInt64.self))
                            window = Int(truncatingIfNeeded: word >> UInt64(bit & 7)) & mask
                        } else {
                            window = Self.bits(base, readable, at: bit, count: width)
                        }
                        let entry = table[window]
                        positions[lane] = bit + Int(entry & 0xff)
                        output.initializeElement(at: index, to: UInt8(entry >> 8))
                    }
                    initialized = count
                }
            }
        }
    }
}
