/// Codes one LZFSE `bvx2` block the way the platform does.
///
/// Literals are padded with zeros to a multiple of four; a distance equal
/// to the previous one is coded as 0. Symbol counts are normalized to 64
/// (L, M), 256 (D) and 1024 (literal) states (`normalize`), the frequency
/// tables are packed after the 32-byte header, and the payloads follow:
/// literals from last to first, four at a time on four states (starting
/// at 0), flushed after each four; then eight zero bytes and the matches
/// from last to first (each D, M, L as extra bits then symbol state bits,
/// states starting at 0), flushed after each match.
enum LZFSEBlockCoder {
    private static let lBase = Array(0...15) + [16, 20, 28, 60]
    private static let lExtra = [Int](repeating: 0, count: 16) + [2, 3, 5, 8]
    private static let mBase = Array(0...15) + [16, 24, 56, 312]
    private static let mExtra = [Int](repeating: 0, count: 16) + [3, 5, 8, 11]
    private static let dExtra = (0..<64).map { $0 / 4 }
    private static let dBase = [
        0, 1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 28, 36, 44, 52, 60, 76, 92, 108, 124, 156, 188, 220, 252, 316,
        380, 444, 508, 636, 764, 892, 1020, 1276, 1532, 1788, 2044, 2556, 3068, 3580, 4092, 5116, 6140, 7164, 8188,
        10236, 12284, 14332, 16380, 20476, 24572, 28668, 32764, 40956, 49148, 57340, 65532, 81916, 98300, 114684,
        131068, 163836, 196604, 229372,
    ]

    private static func symbol(_ bases: [Int], _ value: Int) -> Int {
        var low = 0
        var high = bases.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if bases[middle] <= value { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Scales `counts` to frequencies summing to `states`: each count c
    /// becomes ((c * (2^31 / total) mod 2^32) >> (clz(states) - 1) + 1) >> 1
    /// (at least 1 when c is nonzero). The difference goes to the first most
    /// frequent symbol when the overshoot is under a quarter of its
    /// frequency; otherwise it is taken from all symbols above 1, (f - 1)
    /// >> s at a time for s = 3, 2, 1, ... in symbol order.
    static func normalize(_ counts: [Int], states: Int) -> [Int] {
        let total = counts.reduce(0, +)
        let shift = UInt32(states).leadingZeroBitCount - 1
        let step = total == 0 ? 0 : (1 << 31) / total
        var remaining = states
        var largest = 0
        var largestSymbol = 0
        var frequencies = counts.map { count -> Int in
            var frequency = ((count &* step) & 0xffff_ffff) >> shift
            frequency = (frequency + 1) >> 1
            if frequency == 0, count != 0 { frequency = 1 }
            return frequency
        }
        for (symbol, frequency) in frequencies.enumerated() {
            remaining -= frequency
            if frequency > largest {
                largest = frequency
                largestSymbol = symbol
            }
        }
        if -remaining < largest >> 2 {
            frequencies[largestSymbol] += remaining
        } else {
            var overrun = -remaining
            var shift = 3
            while overrun != 0 {
                for symbol in frequencies.indices where frequencies[symbol] > 1 {
                    let taken = min((frequencies[symbol] - 1) >> shift, overrun)
                    frequencies[symbol] -= taken
                    overrun -= taken
                    if overrun == 0 { break }
                }
                shift -= 1
            }
        }
        return frequencies
    }

    private struct EncoderEntry {
        var threshold = 0
        var bits = 0
        var deltaHigh = 0
        var deltaLow = 0
    }

    private static func encoderTable(_ frequencies: [Int], states: Int) -> [EncoderEntry] {
        var table = [EncoderEntry](repeating: EncoderEntry(), count: frequencies.count)
        var offset = 0
        let stateZeros = UInt32(states).leadingZeroBitCount
        for (symbol, frequency) in frequencies.enumerated() where frequency != 0 {
            let bits = UInt32(frequency).leadingZeroBitCount - stateZeros
            table[symbol] = EncoderEntry(
                threshold: (frequency << bits) - states, bits: bits,
                deltaHigh: offset - frequency + (states >> bits),
                deltaLow: offset - frequency + (states >> ((bits - 1) & 31)))
            offset += frequency
        }
        return table
    }

    /// The bit writer: bits accumulate upward; a flush writes the whole
    /// bytes, a finish rounds up and leaves the (negative) unused bit count.
    private struct BitWriter {
        var bytes: [UInt8] = []
        var accumulator: UInt64 = 0
        var count = 0

        mutating func push(_ bits: Int, _ value: Int) {
            accumulator |= (UInt64(truncatingIfNeeded: value) & ((1 << UInt64(bits)) &- 1)) << UInt64(count)
            count += bits
        }

        mutating func flush() {
            let whole = count & ~7
            for index in 0..<(whole / 8) { bytes.append(UInt8(truncatingIfNeeded: accumulator >> UInt64(8 * index))) }
            accumulator = whole == 64 ? 0 : accumulator >> UInt64(whole)
            count -= whole
        }

        mutating func finish() {
            let whole = (count + 7) & ~7
            for index in 0..<(whole / 8) { bytes.append(UInt8(truncatingIfNeeded: accumulator >> UInt64(8 * index))) }
            accumulator = 0
            count -= whole
        }

        mutating func encode(_ state: inout Int, _ table: [EncoderEntry], _ symbol: Int) {
            let entry = table[symbol]
            let high = state >= entry.threshold
            let bits = high ? entry.bits : entry.bits - 1
            push(bits, state)
            state = (high ? entry.deltaHigh : entry.deltaLow) + (state >> bits)
        }
    }

    private static func frequencyCode(_ value: Int) -> (code: Int, bits: Int) {
        switch value {
        case 0: (0, 2)
        case 1: (2, 2)
        case 2: (1, 3)
        case 3: (5, 3)
        case 4...7: ([3, 11, 19, 27][value - 4], 5)
        case 8...23: (7 + (value - 8) << 4, 8)
        default: (15 + (value - 24) << 4, 14)
        }
    }

    /// The block, or nil when it does not fit in `room` bytes.
    static func code(
        literals rawLiterals: [UInt8], literalLengths: [Int], matchLengths: [Int], distances rawDistances: [Int],
        room: Int
    ) -> [UInt8]? {
        let paddedLiteralCount = (rawLiterals.count + 3) & ~3
        var lCounts = [Int](repeating: 0, count: 20)
        var mCounts = [Int](repeating: 0, count: 20)
        var dCounts = [Int](repeating: 0, count: 64)
        var literalCounts = [Int](repeating: 0, count: 256)
        for value in literalLengths { lCounts[symbol(lBase, value)] += 1 }
        for value in matchLengths { mCounts[symbol(mBase, value)] += 1 }
        var previousDistance = 0
        for value in rawDistances {
            dCounts[symbol(dBase, value == previousDistance ? 0 : value)] += 1
            previousDistance = value
        }
        for byte in rawLiterals { literalCounts[Int(byte)] += 1 }
        literalCounts[0] += paddedLiteralCount - rawLiterals.count
        guard room >= 752 else { return nil }
        let lFrequencies = normalize(lCounts, states: 64)
        let mFrequencies = normalize(mCounts, states: 64)
        let dFrequencies = normalize(dCounts, states: 256)
        let literalFrequencies = normalize(literalCounts, states: 1024)

        var table = [UInt8]()
        let frequencyCount = lFrequencies.count + mFrequencies.count + dFrequencies.count + literalFrequencies.count
        table.reserveCapacity((frequencyCount * 14 + 7) / 8)
        var accumulator = 0
        var pending = 0
        func appendFrequencies(_ frequencies: [Int]) {
            for value in frequencies {
                let (code, bits) = frequencyCode(value)
                accumulator |= code << pending
                pending += bits
                while pending >= 8 {
                    table.append(UInt8(accumulator & 0xff))
                    accumulator >>= 8
                    pending -= 8
                }
            }
        }
        appendFrequencies(lFrequencies)
        appendFrequencies(mFrequencies)
        appendFrequencies(dFrequencies)
        appendFrequencies(literalFrequencies)
        if pending > 0 { table.append(UInt8(accumulator & 0xff)) }
        let headerSize = 32 + table.count

        let literalTable = encoderTable(literalFrequencies, states: 1024)
        var literalWriter = BitWriter()
        var literalStates = [0, 0, 0, 0]
        var index = paddedLiteralCount
        if index != rawLiterals.count {
            guard headerSize + literalWriter.bytes.count + 16 <= room else { return nil }
            for lane in stride(from: 3, through: 0, by: -1) {
                let position = index - 4 + lane
                let byte = position < rawLiterals.count ? rawLiterals[position] : 0
                literalWriter.encode(&literalStates[lane], literalTable, Int(byte))
            }
            literalWriter.flush()
            index -= 4
        }
        while index > 0 {
            guard headerSize + literalWriter.bytes.count + 16 <= room else { return nil }
            for lane in stride(from: 3, through: 0, by: -1) {
                literalWriter.encode(&literalStates[lane], literalTable, Int(rawLiterals[index - 4 + lane]))
            }
            literalWriter.flush()
            index -= 4
        }
        literalWriter.finish()
        let literalPayload = literalWriter.bytes
        var used = headerSize + literalPayload.count
        guard used + 8 <= room else { return nil }

        let lTable = encoderTable(lFrequencies, states: 64)
        let mTable = encoderTable(mFrequencies, states: 64)
        let dTable = encoderTable(dFrequencies, states: 256)
        var matchWriter = BitWriter()
        matchWriter.bytes = [UInt8](repeating: 0, count: 8)
        var lState = 0, mState = 0, dState = 0
        for match in literalLengths.indices.reversed() {
            guard used + matchWriter.bytes.count + 16 <= room else { return nil }
            let rawDistance = rawDistances[match]
            let distance = rawDistance == (match == 0 ? 0 : rawDistances[match - 1]) ? 0 : rawDistance
            let length = matchLengths[match], literalCount = literalLengths[match]
            var code = symbol(dBase, distance)
            matchWriter.push(dExtra[code], distance - dBase[code])
            matchWriter.encode(&dState, dTable, code)
            code = symbol(mBase, length)
            matchWriter.push(mExtra[code], length - mBase[code])
            matchWriter.encode(&mState, mTable, code)
            code = symbol(lBase, literalCount)
            matchWriter.push(lExtra[code], literalCount - lBase[code])
            matchWriter.encode(&lState, lTable, code)
            matchWriter.flush()
        }
        matchWriter.finish()
        used += matchWriter.bytes.count

        func le(_ value: UInt64, _ count: Int) -> [UInt8] {
            (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
        }
        let rawBytes = literalLengths.reduce(0, +) + matchLengths.reduce(0, +)
        let fields0 = UInt64(paddedLiteralCount) | UInt64(literalPayload.count) << 20
            | UInt64(literalLengths.count) << 40 | UInt64(literalWriter.count + 7) << 60
        let fields1 = UInt64(literalStates[0]) | UInt64(literalStates[1]) << 10 | UInt64(literalStates[2]) << 20
            | UInt64(literalStates[3]) << 30 | UInt64(matchWriter.bytes.count) << 40
            | UInt64(matchWriter.count + 7) << 60
        let fields2 = UInt64(headerSize) | UInt64(lState) << 32 | UInt64(mState) << 42 | UInt64(dState) << 52
        var block = Array("bvx2".utf8) + le(UInt64(rawBytes), 4) + le(fields0, 8) + le(fields1, 8) + le(fields2, 8)
        block += table
        block += literalPayload
        block += matchWriter.bytes
        return block
    }
}
