/// A trainable cosl model. Every context slot is a counter of ones and
/// total bits, starting at 1 of 2. Each `update` call makes two passes over
/// its data with fresh hashes: the first counts every bit in the order-1,
/// order-2, order-4 and word contexts the codec uses, the second quantizes
/// those four counters to nibbles and counts the bit in the mixer slot they
/// select. A counter reaching 0xffff0000 bits is halved (rounding up, and
/// kept below certainty) before counting.
final class CoslModel {
    static let quantizer: [UInt8] = [0, 1, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5]
        + [UInt8](repeating: 6, count: 6) + [UInt8](repeating: 7, count: 8) + [UInt8](repeating: 8, count: 8)
        + [UInt8](repeating: 9, count: 6) + [UInt8](repeating: 10, count: 6) + [UInt8](repeating: 11, count: 4)
        + [UInt8](repeating: 12, count: 4) + [13, 13, 14, 15, 15]

    let level: Int
    private var hashedOnes: [UInt32]
    private var hashedTotals: [UInt32]
    private var order1Ones = [UInt32](repeating: 1, count: 0x10000)
    private var order1Totals = [UInt32](repeating: 2, count: 0x10000)
    private var mixerOnes = [UInt32](repeating: 1, count: 0x10000)
    private var mixerTotals = [UInt32](repeating: 2, count: 0x10000)

    init?(level: Int) {
        guard (0...5).contains(level) else { return nil }
        self.level = level
        let entries = (0x40000 << level) | 0x100
        hashedOnes = [UInt32](repeating: 1, count: entries)
        hashedTotals = [UInt32](repeating: 2, count: entries)
    }

    private static func count(_ ones: inout UInt32, _ total: inout UInt32, _ bit: UInt32) {
        if total >= 0xffff_0000 {
            let halfOnes = ones - ones >> 1
            let halfTotal = total - total >> 1
            ones = halfOnes == halfTotal ? halfOnes - 1 : halfOnes
            total = halfTotal
        }
        ones += bit
        total += 1
    }

    private static func nibble(_ ones: UInt32, _ total: UInt32) -> Int {
        let ratio = ((UInt64(ones) << 16) + UInt64(total >> 1)) / UInt64(total)
        return Int(quantizer[Int(ratio >> 10)])
    }

    func update(_ data: UnsafePointer<UInt8>, count: Int) {
        let shift = UInt32(14 - level)
        let multiplier = contextModelHashMultiplier
        for counting in [true, false] {
            var previous = 0x20
            var order2: UInt32 = 0
            var order3: UInt32 = 0
            var order4: UInt32 = 0
            var word: UInt32 = 0
            for index in 0..<count {
                let byte = UInt32(data[index])
                let slots = [Int(order2 >> shift), Int(order4 >> shift), Int(word >> shift)]
                var partial = 1
                for bitIndex in stride(from: 7, through: 0, by: -1) {
                    let bit = byte >> UInt32(bitIndex) & 1
                    let order1 = previous << 8 + partial
                    if counting {
                        Self.count(&order1Ones[order1], &order1Totals[order1], bit)
                        for base in slots {
                            Self.count(&hashedOnes[base + partial], &hashedTotals[base + partial], bit)
                        }
                    } else {
                        var mixer = Self.nibble(order1Ones[order1], order1Totals[order1])
                        for base in slots {
                            mixer = mixer << 4 | Self.nibble(hashedOnes[base + partial], hashedTotals[base + partial])
                        }
                        Self.count(&mixerOnes[mixer], &mixerTotals[mixer], bit)
                    }
                    partial = partial << 1 | Int(bit)
                }
                let nextOrder2 = (byte | UInt32(previous) << 8) &* multiplier
                let nextOrder3 = (order2 &+ byte) &* multiplier
                order4 = (order3 &+ byte) &* multiplier
                order2 = nextOrder2
                order3 = nextOrder3
                let folded = (0x41...0x5a).contains(byte) ? byte + 0x20 : byte
                let letter = (0x41...0x5a).contains(folded & 0xdf)
                word = letter || folded >= 0x80 ? (word &+ folded) &* multiplier : 0
                previous = Int(byte)
            }
        }
    }

    /// The codec file `CoslCodec` reads: counters as packed nibbles, mixer
    /// counters as probabilities ((ones << 8) + total / 2) / total in 1...255.
    func codecFile(id: UInt32) -> [UInt8] {
        var file = [UInt8]()
        file.reserveCapacity(8 + hashedOnes.count / 2 + 0x18000)
        for shift in stride(from: 0, to: 32, by: 8) { file.append(UInt8(truncatingIfNeeded: id >> UInt32(shift))) }
        file += [0x00, 0x10, UInt8(level), 0]
        for index in stride(from: 0, to: hashedOnes.count, by: 2) {
            file.append(UInt8(
                Self.nibble(hashedOnes[index], hashedTotals[index])
                    | Self.nibble(hashedOnes[index + 1], hashedTotals[index + 1]) << 4))
        }
        for index in stride(from: 0, to: 0x10000, by: 2) {
            file.append(UInt8(
                Self.nibble(order1Ones[index], order1Totals[index])
                    | Self.nibble(order1Ones[index + 1], order1Totals[index + 1]) << 4))
        }
        for index in 0..<0x10000 {
            let total = UInt64(mixerTotals[index])
            let probability = ((UInt64(mixerOnes[index]) << 8) + total >> 1) / total
            file.append(UInt8(min(max(probability, 1), 255)))
        }
        return file
    }
}

/// A trainable cosmix model, trained online in one pass. Every slot is a
/// counter (ones and total, starting at 1 of 2, or 4 of 8 for the mixing
/// tables) with a check byte. For each bit every slot is read — its counter
/// quantized to a nibble when its check matches, 8 otherwise — then counts
/// the bit four times (halving first beyond 0xffff0000) and takes the
/// context's check: order 1, the hashed orders 2-6 and word in that order,
/// then the first and second mixing slots, then the final slot.
final class CosmixModel {
    static let quantizer: [UInt8] = [
        0, 1, 2, 3, 4, 4, 5, 5, 5, 6, 6, 6, 7, 7, 7, 7, 8, 8, 8, 8, 9, 9, 9, 10, 10, 10, 11, 11,
        12, 13, 14, 15, 0,
    ]

    private struct Slots {
        var ones: [UInt32]
        var totals: [UInt32]
        var checks: [UInt8]

        init(count: Int, ones: UInt32, total: UInt32) {
            self.ones = [UInt32](repeating: ones, count: count)
            totals = [UInt32](repeating: total, count: count)
            checks = [UInt8](repeating: 0, count: count)
        }

        func nibble(_ index: Int) -> Int {
            Int(CosmixModel.quantizer[Int(((UInt64(ones[index]) << 16) / UInt64(totals[index])) >> 11)])
        }

        /// Reads the slot's nibble under `check`, then counts `bit`.
        mutating func readAndCount(_ index: Int, check: Int, bit: UInt32) -> Int {
            let value = (Int(checks[index]) ^ check) & 0xf == 0 ? nibble(index) : 8
            if totals[index] > 0xffff_0000 {
                totals[index] -= totals[index] >> 1
                ones[index] >>= 1
            }
            ones[index] += 4 * bit
            totals[index] += 4
            checks[index] = UInt8(truncatingIfNeeded: check)
            return value
        }

        /// Codec bytes: quantized counter in the high nibble, check in the low.
        func packed() -> [UInt8] {
            ones.indices.map { UInt8(nibble($0) << 4 | Int(checks[$0] & 0xf)) }
        }
    }

    let level: Int
    private var hashed: Slots
    private var order1 = Slots(count: 0x10000, ones: 1, total: 2)
    private var mixLow = Slots(count: 0x1000, ones: 4, total: 8)
    private var mixHigh = Slots(count: 0x1000, ones: 4, total: 8)
    private var final = Slots(count: 0x1000, ones: 4, total: 8)

    init?(level: Int) {
        guard (0...5).contains(level) else { return nil }
        self.level = level
        hashed = Slots(count: (1 << (20 + level)) | 0x100, ones: 1, total: 2)
    }

    func update(_ data: UnsafePointer<UInt8>, count: Int) {
        let shift = UInt32(12 - level)
        let multiplier = contextModelHashMultiplier
        var previous = 0x20
        var hashes = [UInt32](repeating: 0, count: 6)   // orders 2-6, word
        for index in 0..<count {
            let byte = UInt32(data[index])
            let bases = hashes.map { Int($0 >> shift) }
            let checks = hashes.map { Int($0 & 0xff) }
            var partial = 1
            for bitIndex in stride(from: 7, through: 0, by: -1) {
                let bit = byte >> UInt32(bitIndex) & 1
                let n0 = order1.readAndCount(previous << 8 + partial, check: partial, bit: bit)
                var n = [Int](repeating: 0, count: 6)
                for context in 0..<6 {
                    n[context] = hashed.readAndCount(bases[context] + partial, check: checks[context], bit: bit)
                }
                let low = mixLow.readAndCount(n[0] << 8 | n[1] << 4 | n[2], check: 0, bit: bit)
                let high = mixHigh.readAndCount(n[3] << 8 | n[4] << 4 | n[5], check: 0, bit: bit)
                _ = final.readAndCount(n0 << 8 | low << 4 | high, check: 0, bit: bit)
                partial = partial << 1 | Int(bit)
            }
            hashes[5] = byte < 0x21 ? 0 : (hashes[5] &+ byte) &* multiplier
            for order in stride(from: 4, through: 1, by: -1) {
                hashes[order] = (hashes[order - 1] &+ byte) &* multiplier
            }
            hashes[0] = (byte | UInt32(previous) << 8) &* multiplier
            previous = Int(byte)
        }
    }

    /// The codec file `CosmixCodec` reads; final slots become probabilities
    /// ((ones << 16) / total) >> 8, at least 1.
    func codecFile(id: UInt32) -> [UInt8] {
        var file = [UInt8]()
        for shift in stride(from: 0, to: 32, by: 8) { file.append(UInt8(truncatingIfNeeded: id >> UInt32(shift))) }
        file += [0x01, 0x00, UInt8(level), 0]
        file += hashed.packed()
        file += order1.packed()
        file += mixLow.packed()
        file += mixHigh.packed()
        for index in 0..<0x1000 {
            let probability = ((UInt64(final.ones[index]) << 16) / UInt64(final.totals[index])) >> 8
            file.append(UInt8(truncatingIfNeeded: max(probability, 1)))
        }
        return file
    }
}
