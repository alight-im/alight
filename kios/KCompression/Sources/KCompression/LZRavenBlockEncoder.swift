/// One decision of the LZRAVEN parser.
enum LZRavenToken: Equatable {
    case literal
    /// One byte from the most recent distance (command 7).
    case shortRepeat
    /// A match at recent distance `index` (commands 8-15).
    case recentMatch(index: Int, length: Int)
    /// A match at a new distance (commands 0-6).
    case match(length: Int, distance: Int)

    var length: Int {
        switch self {
        case .literal, .shortRepeat: 1
        case .recentMatch(_, let length), .match(let length, _): length
        }
    }
}

/// Encodes LZRAVEN blocks. A forward pass codes the block-size change, the
/// stream's first byte and the parser's tokens exactly as the decoder will
/// read them, updating the model and recording each field as a probability
/// interval or a run of raw bits. A backward pass then runs the eight rANS
/// lanes over the records from last to first (record i belongs to lane
/// i & 7), each lane starting from 2^32 plus one little-endian word of the
/// block's last 32 bytes, which the decoder recovers from the final states.
struct LZRavenBlockEncoder {
    private enum Record {
        case interval(start: UInt32, end: UInt32)
        case raw(bits: Int, value: UInt32)
    }

    static let lamContext = [4, 3, 3, 2, 1, 2, 1, 2, 1, 0, 0, 0, 0, 0]
    static let nextStateAfterLiteral = [0, 0, 0, 2, 3, 1, 5, 1, 7, 4, 6, 8, 6, 8]

    private var records: [Record] = []

    /// Encodes the block of `count` bytes at `start` of `source`, returning
    /// the payload, or nil when it does not fit in `capacity` bytes (it
    /// must leave at least one word spare) or the block is under 64 bytes.
    /// The model, cost caches and parser carry the block's effects.
    static func encode(
        source: [UInt8], start: Int, count: Int, capacity: Int,
        model: inout LZRavenModel, parser: inout LZRavenOptimalParser
    ) -> [UInt8]? {
        guard count >= 64 else { return nil }
        var encoder = LZRavenBlockEncoder()
        parser.beginBlock(model: model)
        let delta = UInt32(truncatingIfNeeded: count) &- model.sizeTotal
        let zigzag = (delta << 1) ^ (0 &- (delta >> 31))
        let value = UInt64(zigzag) + 1
        let bits = 63 - value.leadingZeroBitCount
        encoder.records.append(.raw(bits: 5, value: UInt32(bits)))
        if bits > 0 {
            encoder.records.append(.raw(bits: bits, value: UInt32(truncatingIfNeeded: value & ((1 << UInt64(bits)) - 1))))
        }
        model.sizeTotal = UInt32(count)
        var position = start
        if start == 0 {
            encoder.records.append(.raw(bits: 8, value: UInt32(source[0])))
            position = 1
        }
        let end = start + count - 32
        while position < end {
            let token = parser.nextToken(model: model, position: position, end: end)
            encoder.code(token, at: position, source: source, model: &model)
            parser.didCode(token, at: position, model: model)
            position += token.length
        }
        guard position == end, capacity >= 4 else { return nil }
        let words = encoder.lanes(tail: source[end..<(end + 32)])
        guard words.count <= capacity / 4 - 1 else { return nil }
        var payload = [UInt8]()
        payload.reserveCapacity(words.count * 4)
        for word in words {
            for byte in 0..<4 { payload.append(UInt8(truncatingIfNeeded: word >> UInt32(8 * byte))) }
        }
        return payload
    }

    private mutating func bit(_ model: inout LZRavenModel, _ index: Int, _ one: Bool) {
        let probability = model.tables[index]
        if one {
            records.append(.interval(start: UInt32(probability), end: 0x4000))
            model.tables[index] = probability - probability >> 5
        } else {
            records.append(.interval(start: 0, end: UInt32(probability)))
            model.tables[index] = probability + (0x4000 - probability) >> 5
        }
    }

    private mutating func symbol(_ model: inout LZRavenModel, _ base: Int, rate: Int, _ symbol: Int) {
        let start = symbol == 0 ? 0 : UInt32(model.tables[base + symbol - 1] & 0x3fff)
        records.append(.interval(start: start, end: UInt32(model.tables[base + symbol])))
        let ceiling = rate == 6 ? 0x403f : 0x407f
        for entry in 0..<16 {
            let current = Int(model.tables[base + entry])
            let target = entry >= symbol ? ceiling - 32 * (15 - entry) : 32 * (entry + 1)
            let step = Int(Int16(truncatingIfNeeded: target - current)) >> rate
            model.tables[base + entry] = UInt16(truncatingIfNeeded: current + step)
        }
    }

    /// The symbols of a length-ladder value (see `LZRavenBlockDecoder`).
    private mutating func ladder(
        _ model: inout LZRavenModel, _ value: Int,
        first: Int, extensionTable: Int, lowTable: Int, wideTable: Int
    ) {
        switch value {
        case ...9:
            symbol(&model, first, rate: 6, value)
        case ...25:
            symbol(&model, first, rate: 6, 10)
            symbol(&model, extensionTable, rate: 6, value - 10)
        case 330:
            symbol(&model, first, rate: 6, 15)
        default:
            let high = (value + 150) >> 4
            if high <= 13 {
                symbol(&model, first, rate: 6, high)
            } else {
                symbol(&model, first, rate: 6, 14)
                symbol(&model, wideTable, rate: 6, high - 14)
            }
            symbol(&model, lowTable, rate: 6, (value + 150) & 15)
        }
    }

    private mutating func code(_ token: LZRavenToken, at position: Int, source: [UInt8], model: inout LZRavenModel) {
        typealias Table = LZRavenModel.Table
        let slot = position & 3
        let state = model.state
        let flag = Table.binary + state * 4 + slot
        switch token {
        case .literal:
            bit(&model, flag, true)
            let byte = Int(source[position])
            let high = byte >> 4, low = byte & 15
            let context = slot * 4 + Int(source[position - 1]) >> 6
            if state < 3 {
                symbol(&model, Table.literalHigh + context * 16, rate: 7, high)
                symbol(&model, Table.literalLow + (context * 16 + high) * 16, rate: 7, low)
            } else {
                let matched = Int(source[position - model.recentDistances[0]])
                let lam = Self.lamContext[state]
                let previousBits = Int(source[position - 1]) >> 6
                symbol(&model, Table.matchedLiteralHigh + ((lam * 4 + previousBits) * 16 + matched >> 4) * 16, rate: 6, high)
                if high == matched >> 4 {
                    symbol(&model, Table.matchedLiteralLow + (lam * 16 + matched & 15) * 16, rate: 6, low)
                } else {
                    symbol(&model, Table.literalLow + (context * 16 + high) * 16, rate: 7, low)
                }
            }
            model.state = Self.nextStateAfterLiteral[state]
        case .shortRepeat:
            bit(&model, flag, false)
            symbol(&model, Table.command + state * 16, rate: 6, 7)
            model.state = state < 9 ? 9 : 12
        case .match(let length, let distance):
            bit(&model, flag, false)
            let value = distance - 1
            let distanceClass: Int, high: Int, extraBits: Int
            if value < 256 {
                (distanceClass, high, extraBits) = (0, value >> 4, 0)
            } else {
                let bits = Int.bitWidth - value.leadingZeroBitCount - 7
                distanceClass = (bits + 2) / 4
                high = (((bits + 2) % 4) << 2) | ((value >> (bits + 4)) & 3)
                extraBits = bits
            }
            symbol(&model, Table.command + state * 16, rate: 6, distanceClass)
            ladder(&model, length - 2, first: Table.lengthFirst + (distanceClass * 4 + slot) * 16,
                   extensionTable: Table.lengthExtension, lowTable: Table.lengthLow + slot * 16,
                   wideTable: Table.lengthWideExtension)
            symbol(&model, Table.distance + distanceClass * 32, rate: 7, high)
            symbol(&model, Table.distance + distanceClass * 32 + 16, rate: 7, value & 15)
            if distanceClass > 0 {
                records.append(.raw(bits: extraBits, value: UInt32((value >> 4) & ((1 << extraBits) - 1))))
            }
            model.recentDistances.insert(distance, at: 0)
            model.recentDistances.removeLast()
            model.state = state < 9 ? 11 : 13
        case .recentMatch(let index, let length):
            bit(&model, flag, false)
            if length <= 17 {
                symbol(&model, Table.command + state * 16, rate: 6, 8 + index)
                symbol(&model, Table.repShortLength + slot * 16, rate: 6, length - 2)
            } else {
                symbol(&model, Table.command + state * 16, rate: 6, 12 + index)
                ladder(&model, length - 18, first: Table.repLongLength + slot * 16,
                       extensionTable: Table.repLongExtension, lowTable: Table.repLongLow + slot * 16,
                       wideTable: Table.repLongWideExtension)
            }
            let distance = model.recentDistances.remove(at: index)
            model.recentDistances.insert(distance, at: 0)
            model.state = state < 9 ? 10 : 12
        }
    }

    /// Runs the lanes backward over the records and returns the payload
    /// words in stream order.
    private func lanes(tail: ArraySlice<UInt8>) -> [UInt32] {
        var states = (0..<8).map { lane -> UInt64 in
            var word: UInt64 = 0
            for byte in 0..<4 { word |= UInt64(tail[tail.startIndex + lane * 4 + byte]) << UInt64(8 * byte) }
            return 1 << 32 | word
        }
        var emitted = [UInt32]()
        for index in records.indices.reversed() {
            let lane = index & 7
            var state = states[lane]
            switch records[index] {
            case .interval(let start, let end):
                let frequency = UInt64((end &- start) & 0xffff)
                if frequency <= state >> 50 {
                    emitted.append(UInt32(truncatingIfNeeded: state))
                    state >>= 32
                }
                let (quotient, remainder) = state.quotientAndRemainder(dividingBy: frequency)
                state = quotient << 14 &+ remainder &+ UInt64(start)
            case .raw(let bits, let value):
                if state >> UInt64((64 - bits) & 63) != 0 {
                    emitted.append(UInt32(truncatingIfNeeded: state))
                    state >>= 32
                }
                state = state << UInt64(bits) &+ UInt64(value)
            }
            states[lane] = state
        }
        // Fold lanes 7 through 1 into lane 0's state: each contributes its
        // high half as a 5-bit width and that many bits, and its low half.
        var accumulator = states[0]
        var carry: UInt64 = 0
        for lane in stride(from: 7, through: 1, by: -1) {
            let state = states[lane]
            let high = state >> 32
            let width = 63 - high.leadingZeroBitCount
            if width > 0 {
                if accumulator >> UInt64((64 - width) & 63) != 0 {
                    emitted.append(UInt32(truncatingIfNeeded: accumulator))
                    accumulator >>= 32
                }
                accumulator = accumulator << UInt64(width) &+ (high & ((1 << UInt64(width)) - 1))
            }
            if accumulator >> 59 != 0 {
                emitted.append(UInt32(truncatingIfNeeded: accumulator))
                accumulator >>= 32
                carry = UInt64(width & 31) | accumulator << 5
                emitted.append(UInt32(truncatingIfNeeded: carry))
                carry = accumulator >> 27
            } else {
                carry = UInt64(width & 31) | accumulator << 5
                if accumulator >> 27 != 0 {
                    emitted.append(UInt32(truncatingIfNeeded: carry))
                    carry = accumulator >> 27
                }
            }
            accumulator = (carry & 0xffff_ffff) << 32 | (state & 0xffff_ffff)
        }
        return [UInt32(truncatingIfNeeded: carry), UInt32(truncatingIfNeeded: states[1])] + emitted.reversed()
    }
}
