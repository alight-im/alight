/// Failure while decoding an LZRAVEN stream.
enum LZRavenDecodeError: Error {
    case malformed
}

/// The adaptive model of an LZRAVEN stream. It is created once per stream and
/// carries over from block to block: binary and 16-symbol frequency tables,
/// the four recent match distances, the running block-size total and the
/// coder state (0 through 13).
///
/// Tables live in one array of 16-bit entries. A 16-symbol table holds the
/// cumulative frequency at the end of each symbol on a 2^14 scale, so its
/// last entry is always 0x4000.
struct LZRavenModel {
    /// Entry offsets of each table group (16 entries per 16-symbol table).
    enum Table {
        static let binary = 0                  // [state][pos & 3], 56 probabilities
        static let command = 0x38              // [state], 14 tables
        static let matchedLiteralHigh = 0x118  // [context][prev >> 6][match >> 4]
        static let matchedLiteralLow = 0xd18   // [context][match & 15]
        static let literalHigh = 0x1018        // [pos & 3][prev >> 6]
        static let literalLow = 0x1118         // [pos & 3][prev >> 6][high nibble]
        static let repShortLength = 0x2118     // [pos & 3]
        static let repLongLength = 0x2158      // [pos & 3]
        static let repLongLow = 0x2198         // [pos & 3]
        static let repLongExtension = 0x21d8
        static let repLongWideExtension = 0x21e8
        static let lengthFirst = 0x21f8        // [command][pos & 3]
        static let lengthLow = 0x23b8          // [pos & 3]
        static let lengthExtension = 0x23f8
        static let lengthWideExtension = 0x2408
        static let distance = 0x2418           // [command][2]
        static let count = 0x24f8
    }

    var tables: [UInt16]
    var recentDistances = [1, 1, 1, 1]
    var sizeTotal: UInt32 = 0
    var state = 0

    init() {
        var tables = [UInt16](repeating: 0x2000, count: Table.count)
        func fill(_ start: Int, tables count: Int, counts: [Int]) {
            var cumulative = [UInt16]()
            var total = 0
            for value in counts {
                total += value
                cumulative.append(UInt16(total << 8))
            }
            for table in 0..<count {
                for entry in 0..<16 { tables[start + table * 16 + entry] = cumulative[entry] }
            }
        }
        let uniform = [Int](repeating: 4, count: 16)
        fill(Table.command, tables: 9, counts: [17, 1, 1, 1, 1, 1, 1, 17, 17, 1, 1, 1, 1, 1, 1, 1])
        fill(Table.command + 9 * 16, tables: 5, counts: [17, 17, 17] + [Int](repeating: 1, count: 13))
        fill(Table.matchedLiteralHigh, tables: 192, counts: uniform)
        fill(Table.matchedLiteralLow, tables: 48, counts: uniform)
        fill(Table.literalHigh, tables: 16, counts: uniform)
        fill(Table.literalLow, tables: 256, counts: uniform)
        fill(Table.repShortLength, tables: 4, counts: uniform)
        fill(Table.repLongLength, tables: 4, counts: uniform)
        fill(Table.repLongLow, tables: 6, counts: uniform)
        fill(Table.lengthFirst, tables: 28, counts: uniform)
        fill(Table.lengthLow, tables: 6, counts: uniform)
        fill(Table.distance, tables: 14, counts: uniform)
        self.tables = tables
    }
}

/// Eight interleaved rANS decoders over a block payload of little-endian
/// 32-bit words. Each decode uses the next lane in turn; a lane whose state
/// has fallen below 2^32 first shifts in the next payload word (zero once
/// the payload is exhausted, which the block decoder then rejects).
struct LZRavenLanes {
    private let words: UnsafePointer<UInt8>
    let wordCount: Int
    /// Index of the next unread payload word; may run past `wordCount`.
    private(set) var nextWord = 0
    var states = [UInt64](repeating: 0, count: 8)
    var counter = 0

    init(payload: UnsafePointer<UInt8>, byteCount: Int) {
        words = payload
        wordCount = byteCount / 4
    }

    var exhaustedExactly: Bool { nextWord == wordCount }

    func word(_ index: Int) -> UInt64 {
        guard index < wordCount else { return 0 }
        return UInt64(UInt32(littleEndian: UnsafeRawPointer(words + index * 4).loadUnaligned(as: UInt32.self)))
    }

    mutating func takeWord() -> UInt64 {
        defer { nextWord += 1 }
        return word(nextWord)
    }

    mutating func refill(_ lane: Int) -> UInt64 {
        var state = states[lane]
        if state >> 32 == 0 {
            state = state << 32 | takeWord()
            states[lane] = state
        }
        return state
    }

    private mutating func nextLane() -> (lane: Int, state: UInt64) {
        let lane = counter & 7
        counter += 1
        return (lane, refill(lane))
    }

    /// Decodes one bit with adaptive probability `tables[index]` (rate 1/32).
    mutating func bit(_ tables: inout [UInt16], _ index: Int) -> Bool {
        let (lane, state) = nextLane()
        let probability = UInt64(tables[index])
        let slot = state & 0x3fff
        let start: UInt64
        let frequency: UInt64
        let one = slot >= probability
        if one {
            start = probability
            frequency = 0x4000 - probability
            tables[index] = UInt16(probability - probability >> 5)
        } else {
            start = 0
            frequency = probability
            tables[index] = UInt16(probability + (0x4000 - probability) >> 5)
        }
        states[lane] = (state >> 14) &* frequency &+ slot &- start
        return one
    }

    /// Decodes one of 16 symbols with the table at `tables[base...]`, then
    /// moves every entry 1/2^rate of the way toward its target: entries at
    /// or above the symbol toward 0x4000 less 32 per remaining symbol, the
    /// rest toward 32 per preceding symbol.
    mutating func symbol(_ tables: inout [UInt16], _ base: Int, rate: Int) -> Int {
        let (lane, state) = nextLane()
        let slot = Int(state & 0x3fff)
        var symbol = 0
        for entry in 0..<16 where Int(tables[base + entry]) <= slot { symbol += 1 }
        symbol &= 15
        let start = symbol == 0 ? 0 : Int(tables[base + symbol - 1]) & 0x3fff
        let frequency = (Int(tables[base + symbol]) - start) & 0xffff
        let ceiling = rate == 6 ? 0x403f : 0x407f
        for entry in 0..<16 {
            let target = entry >= symbol ? ceiling - 32 * (15 - entry) : 32 * (entry + 1)
            let step = Int(Int16(truncatingIfNeeded: target - Int(tables[base + entry]))) >> rate
            tables[base + entry] = UInt16(truncatingIfNeeded: Int(tables[base + entry]) + step)
        }
        states[lane] = (state >> 14) &* UInt64(frequency) &+ UInt64(slot) &- UInt64(start)
        return symbol
    }

    /// Takes `count` (at most 31) raw bits from the low end of the next lane.
    mutating func rawBits(_ count: Int) -> Int {
        let (lane, state) = nextLane()
        states[lane] = state >> UInt64(count)
        return Int(state & ((1 << UInt64(count)) - 1))
    }
}
