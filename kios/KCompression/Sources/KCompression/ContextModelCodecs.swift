/// A cosl codec: a trained context model stored as a file.
///
/// File layout: LE32 id, LE16 0x1000, LE16 level (0-5); a hashed table of
/// ((0x40000 << level) | 0x100) 4-bit counters, two per byte, low nibble
/// first; a 32 KiB order-1 table of 4-bit counters indexed by
/// (previous byte << 8) + partial byte; and a 64 KiB table mapping four
/// counters to an 8-bit probability.
///
/// Each byte is coded most significant bit first with a partial-byte value
/// that starts at 1. A bit's counters come from the order-1 table and from
/// the hashed table at (hash >> (14 - level)) + partial for three hashes:
/// order 2, a chained order-4 hash, and a case-folded word hash that ASCII
/// non-letters reset. The previous byte starts as a space.
final class CoslCodec: Sendable {
    let id: UInt32
    let level: Int
    private let hashed: [UInt8]
    private let order1: [UInt8]
    private let mixer: [UInt8]

    init?(file: [UInt8]) {
        guard file.count >= 8, Self.le16(file, 4) == 0x1000 else { return nil }
        let level = Self.le16(file, 6)
        guard level <= 5 else { return nil }
        let entries = (0x40000 << level) | 0x100
        let order1Start = 8 + entries / 2
        guard file.count == order1Start + 0x18000 else { return nil }
        id = UInt32(Self.le16(file, 0)) | UInt32(Self.le16(file, 2)) << 16
        self.level = level
        hashed = Array(file[8..<order1Start])
        order1 = Array(file[order1Start..<order1Start + 0x8000])
        mixer = Array(file[order1Start + 0x8000..<order1Start + 0x18000])
    }

    private static func le16(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    private static func nibble(_ table: [UInt8], _ index: Int) -> Int {
        Int(table[index >> 1] >> UInt8((index & 1) * 4)) & 15
    }

    /// Runs the model over `count` bytes: encoders take each byte from
    /// `input`, decoders store each byte to `output`.
    func code<Coder: ContextModelBitCoder>(
        _ coder: inout Coder, count: Int,
        input: UnsafePointer<UInt8>? = nil, output: UnsafeMutablePointer<UInt8>? = nil
    ) {
        let shift = UInt32(14 - level)
        let multiplier = contextModelHashMultiplier
        var previous = 0x20
        var order2: UInt32 = 0
        var order3: UInt32 = 0
        var order4: UInt32 = 0
        var word: UInt32 = 0
        for index in 0..<count {
            let base2 = Int(order2 >> shift)
            let base4 = Int(order4 >> shift)
            let baseWord = Int(word >> shift)
            let target = Int(input?[index] ?? 0)
            var bit = 1
            var partial = 1
            while partial < 0x100 {
                let n1 = Self.nibble(order1, partial + previous << 8)
                let n2 = Self.nibble(hashed, partial + base2)
                let n3 = Self.nibble(hashed, partial + base4)
                let n4 = Self.nibble(hashed, partial + baseWord)
                let probability = UInt32(mixer[n1 << 12 | n2 << 8 | n3 << 4 | n4])
                partial = partial << 1 | Int(coder.code(UInt32(target >> (8 - bit)) & 1, probability: probability))
                bit += 1
            }
            let byte = UInt32(partial & 0xff)
            output?[index] = UInt8(byte)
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

/// A cosmix codec: a trained context-mixing model stored as a file.
///
/// File layout: LE32 id, LE16 1, LE16 level (0-5); a hashed table of
/// ((1 << (20 + level)) | 0x100) one-byte slots; a 64 KiB order-1 table
/// indexed by (previous byte << 8) + partial byte; and three 4 KiB mixing
/// tables. A slot holds a 4-bit counter in its high nibble and a check in
/// its low nibble; a slot whose check differs from the context's (the
/// partial byte for order 1, the hash's low nibble otherwise) reads as 8.
///
/// Each bit gathers seven counters — order 1, chained hashes of orders 2
/// through 6, and a word hash that bytes up to 0x20 reset — indexing the
/// hashed table at (hash >> (12 - level)) + partial. The first mixing table
/// combines orders 2-4, the second orders 5, 6 and the word, and the third
/// maps order 1 with the two mixes' high nibbles to an 8-bit probability.
final class CosmixCodec: Sendable {
    let id: UInt32
    let level: Int
    private let hashed: [UInt8]
    private let order1: [UInt8]
    private let mixLow: [UInt8]
    private let mixHigh: [UInt8]
    private let final: [UInt8]

    init?(file: [UInt8]) {
        guard file.count >= 8, Int(file[4]) | Int(file[5]) << 8 == 1 else { return nil }
        let level = Int(file[6]) | Int(file[7]) << 8
        guard level <= 5 else { return nil }
        let order1Start = 8 + ((1 << (20 + level)) | 0x100)
        guard file.count == order1Start + 0x13000 else { return nil }
        id = UInt32(file[0]) | UInt32(file[1]) << 8 | UInt32(file[2]) << 16 | UInt32(file[3]) << 24
        self.level = level
        hashed = Array(file[8..<order1Start])
        order1 = Array(file[order1Start..<order1Start + 0x10000])
        mixLow = Array(file[order1Start + 0x10000..<order1Start + 0x11000])
        mixHigh = Array(file[order1Start + 0x11000..<order1Start + 0x12000])
        final = Array(file[order1Start + 0x12000..<order1Start + 0x13000])
    }

    private static func counter(_ slot: UInt8, check: Int) -> Int {
        (Int(slot) ^ check) & 0xf == 0 ? Int(slot >> 4) : 8
    }

    /// Runs the model over `count` bytes: encoders take each byte from
    /// `input`, decoders store each byte to `output`.
    func code<Coder: ContextModelBitCoder>(
        _ coder: inout Coder, count: Int,
        input: UnsafePointer<UInt8>? = nil, output: UnsafeMutablePointer<UInt8>? = nil
    ) {
        let shift = UInt32(12 - level)
        let multiplier = contextModelHashMultiplier
        var previous = 0x20
        var hashes = [UInt32](repeating: 0, count: 6)   // orders 2-6, word
        for index in 0..<count {
            func slots(_ context: Int) -> (base: Int, check: Int) {
                (Int(hashes[context] >> shift), Int(hashes[context] & 0xff))
            }
            let (base2, check2) = slots(0)
            let (base3, check3) = slots(1)
            let (base4, check4) = slots(2)
            let (base5, check5) = slots(3)
            let (base6, check6) = slots(4)
            let (baseWord, checkWord) = slots(5)
            let target = Int(input?[index] ?? 0)
            var bit = 1
            var partial = 1
            while partial < 0x100 {
                let n0 = Self.counter(order1[previous << 8 + partial], check: partial)
                let n2 = Self.counter(hashed[base2 + partial], check: check2)
                let n3 = Self.counter(hashed[base3 + partial], check: check3)
                let n4 = Self.counter(hashed[base4 + partial], check: check4)
                let n5 = Self.counter(hashed[base5 + partial], check: check5)
                let n6 = Self.counter(hashed[base6 + partial], check: check6)
                let nWord = Self.counter(hashed[baseWord + partial], check: checkWord)
                let low = Int(mixLow[n2 << 8 | n3 << 4 | n4])
                let high = Int(mixHigh[n5 << 8 | n6 << 4 | nWord])
                let probability = UInt32(final[n0 << 8 | low & 0xf0 | high >> 4])
                partial = partial << 1 | Int(coder.code(UInt32(target >> (8 - bit)) & 1, probability: probability))
                bit += 1
            }
            let byte = UInt32(partial & 0xff)
            output?[index] = UInt8(byte)
            hashes[5] = byte < 0x21 ? 0 : (hashes[5] &+ byte) &* multiplier
            for order in stride(from: 4, through: 1, by: -1) {
                hashes[order] = (hashes[order - 1] &+ byte) &* multiplier
            }
            hashes[0] = (byte | UInt32(previous) << 8) &* multiplier
            previous = Int(byte)
        }
    }
}
