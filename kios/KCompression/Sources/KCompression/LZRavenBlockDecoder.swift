/// Decodes the compressed blocks of an LZRAVEN stream.
///
/// A block payload is a sequence of little-endian 32-bit words feeding eight
/// interleaved rANS lanes. It opens with the lanes' initial states and a
/// zigzag-coded change to the running block-size total; the stream's first
/// byte is taken raw from a lane. Each position then decodes a binary
/// literal-or-command flag in context (state, position & 3):
///
/// - Literals code their high and low nibbles. In states below 3 the
///   contexts are position & 3 and the previous byte's top two bits; after a
///   match the high nibble is conditioned on the byte at the most recent
///   distance, and so is the low nibble while the high nibbles agree.
/// - Commands 0 through 6 are matches with a new distance (the command is the
///   distance class); 7 repeats one byte from the most recent distance; 8
///   through 11 and 12 through 15 reuse recent distance (command & 3) with a
///   short or long length.
///
/// The last 32 bytes of a block are the low words of the eight final lane
/// states, and the payload must be consumed exactly.
struct LZRavenBlockDecoder {
    private static let lamContext = [4, 3, 3, 2, 1, 2, 1, 2, 1, 0, 0, 0, 0, 0]
    private static let nextStateAfterLiteral = [0, 0, 0, 2, 3, 1, 5, 1, 7, 4, 6, 8, 6, 8]

    /// Decodes one block at `start` in `destination`, returning its length.
    static func decode(
        payload: UnsafePointer<UInt8>, byteCount: Int,
        model: inout LZRavenModel,
        destination: UnsafeMutablePointer<UInt8>, capacity: Int, start: Int
    ) throws(LZRavenDecodeError) -> Int {
        var lanes = LZRavenLanes(payload: payload, byteCount: byteCount)
        let sizeCode = initialize(&lanes)
        let delta = (0 &- (sizeCode & 1)) ^ (sizeCode >> 1)
        model.sizeTotal = model.sizeTotal &+ delta
        let total = Int(model.sizeTotal)
        guard (64...0x80_000).contains(total), total <= capacity - start else { throw .malformed }

        var position = start
        if position == 0 {
            let lane = lanes.counter & 7
            lanes.counter += 1
            let state = lanes.refill(lane)
            destination[0] = UInt8(truncatingIfNeeded: state)
            lanes.states[lane] = state >> 8
            position = 1
        }
        guard model.recentDistances.allSatisfy({ $0 <= position }) else { throw .malformed }

        let end = start + total - 32
        typealias Table = LZRavenModel.Table
        while position < end {
            let slot = position & 3
            let previous = Int(destination[position - 1])
            let state = model.state
            if lanes.bit(&model.tables, Table.binary + state * 4 + slot) {
                let context = slot * 4 + previous >> 6
                let high: Int
                let low: Int
                if state < 3 {
                    high = lanes.symbol(&model.tables, Table.literalHigh + context * 16, rate: 7)
                    low = lanes.symbol(&model.tables, Table.literalLow + (context * 16 + high) * 16, rate: 7)
                } else {
                    let matched = Int(destination[position - model.recentDistances[0]])
                    let lam = lamContext[state]
                    high = lanes.symbol(
                        &model.tables,
                        Table.matchedLiteralHigh + ((lam * 4 + previous >> 6) * 16 + matched >> 4) * 16, rate: 6)
                    if high == matched >> 4 {
                        low = lanes.symbol(&model.tables, Table.matchedLiteralLow + (lam * 16 + matched & 15) * 16, rate: 6)
                    } else {
                        low = lanes.symbol(&model.tables, Table.literalLow + (context * 16 + high) * 16, rate: 7)
                    }
                }
                destination[position] = UInt8(high << 4 | low)
                position += 1
                model.state = nextStateAfterLiteral[state]
                continue
            }

            let command = lanes.symbol(&model.tables, Table.command + state * 16, rate: 6)
            if command == 7 {
                destination[position] = destination[position - model.recentDistances[0]]
                position += 1
                model.state = state < 9 ? 9 : 12
                continue
            }
            let length: Int
            let distance: Int
            if command < 7 {
                let first = lanes.symbol(&model.tables, Table.lengthFirst + (command * 4 + slot) * 16, rate: 6)
                length = 2 + lengthLadder(
                    first, lanes: &lanes, tables: &model.tables,
                    extensionTable: Table.lengthExtension, lowTable: Table.lengthLow + slot * 16,
                    wideTable: Table.lengthWideExtension)
                let classBase = Table.distance + command * 32
                let high = lanes.symbol(&model.tables, classBase, rate: 7)
                let low = lanes.symbol(&model.tables, classBase + 16, rate: 7)
                if command == 0 {
                    distance = high * 16 + low + 1
                } else {
                    let extraBits = high >> 2 + 4 * command - 2
                    let extra = UInt32(truncatingIfNeeded: lanes.rawBits(extraBits))
                    let leading = UInt32(4 | high & 3) << UInt32(extraBits + 4)
                    distance = Int(leading &+ extra << 4 &+ UInt32(low) &+ 1)
                }
                guard distance <= position else { throw .malformed }
                model.recentDistances.insert(distance, at: 0)
                model.recentDistances.removeLast()
                model.state = state < 9 ? 11 : 13
            } else {
                if command <= 11 {
                    length = 2 + lanes.symbol(&model.tables, Table.repShortLength + slot * 16, rate: 6)
                } else {
                    let first = lanes.symbol(&model.tables, Table.repLongLength + slot * 16, rate: 6)
                    length = 18 + lengthLadder(
                        first, lanes: &lanes, tables: &model.tables,
                        extensionTable: Table.repLongExtension, lowTable: Table.repLongLow + slot * 16,
                        wideTable: Table.repLongWideExtension)
                }
                distance = model.recentDistances.remove(at: command & 3)
                model.recentDistances.insert(distance, at: 0)
                model.state = state < 9 ? 10 : 12
            }
            guard position + length <= end else { throw .malformed }
            var remaining = length
            while remaining > 0 {
                let chunk = min(remaining, distance)
                (destination + position).update(from: destination + position - distance, count: chunk)
                position += chunk
                remaining -= chunk
            }
        }
        guard position == end else { throw .malformed }
        for lane in 0..<8 {
            let word = UInt32(truncatingIfNeeded: lanes.states[lane])
            for byte in 0..<4 { destination[end + lane * 4 + byte] = UInt8(truncatingIfNeeded: word >> (8 * byte)) }
        }
        guard lanes.exhaustedExactly else { throw .malformed }
        return total
    }

    /// Lengths beyond the first symbol: 0-9 directly, 10 adds an extension
    /// symbol, 11-13 and 14 (with a wide extension) combine with a low
    /// symbol as 16 * value + low - 150, and 15 means 330.
    private static func lengthLadder(
        _ first: Int, lanes: inout LZRavenLanes, tables: inout [UInt16],
        extensionTable: Int, lowTable: Int, wideTable: Int
    ) -> Int {
        switch first {
        case ...9: return first
        case 10: return 10 + lanes.symbol(&tables, extensionTable, rate: 6)
        case 15: return 330
        default:
            let value = first == 14 ? 14 + lanes.symbol(&tables, wideTable, rate: 6) : first
            return value * 16 + lanes.symbol(&tables, lowTable, rate: 6) - 150
        }
    }

    /// Reads the lanes' initial states and returns the block-size code. The
    /// header is a bit sequence read low bit first from a 64-bit window over
    /// the payload words: for lanes 1-7 a word becomes the state's low half
    /// and a 5-bit count n then n bits give the high half (1 << n) + bits;
    /// lane 0 takes what remains of the window. A final 5-bit count n then n
    /// bits from lane 1 give the size code (bits + 2^n - 1, or 0 when n is 0).
    private static func initialize(_ lanes: inout LZRavenLanes) -> UInt32 {
        let first = lanes.takeWord()
        let second = lanes.takeWord()
        var window = second | first << 32
        for lane in 1..<8 {
            let current = window >> 32 != 0 ? window : window << 32 | lanes.takeWord()
            var count: UInt64 = 0
            var bits: UInt64 = 0
            if lanes.nextWord >= lanes.wordCount {
                _ = lanes.takeWord()
                window = (current >> 5) & 0x7ff_ffff_f800_0000
            } else {
                let header = lanes.takeWord()
                window = ((current & 0xffff_ffff_0000_0000) | header) >> 5
                count = header & 0x1f
                if count != 0 {
                    if current >> 37 == 0 {
                        window = lanes.takeWord() | window << 32
                    }
                    bits = (window & 0xffff_ffff) & ((1 << count) - 1)
                    window >>= count
                }
            }
            let high = UInt64(UInt32(truncatingIfNeeded: bits + (1 << count)))
            lanes.states[lane] = (current & 0xffff_ffff) | high << 32
        }
        if window >> 32 == 0 {
            window = window << 32 | lanes.takeWord()
        }
        lanes.states[0] = window >> 5
        let count = window & 0x1f
        guard count != 0 else {
            lanes.counter = 1
            return 0
        }
        let state = lanes.refill(1)
        let bits = (state & 0xffff_ffff) & ((1 << count) - 1)
        lanes.states[1] = state >> count
        lanes.counter = 2
        return UInt32(truncatingIfNeeded: bits + (1 << count) - 1)
    }
}
