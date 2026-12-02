/// Codes one bit with probability `probability`/256 of being 1. Decoders
/// ignore `bit` and return the decoded bit; encoders code `bit` and return it.
protocol ContextModelBitCoder {
    mutating func code(_ bit: UInt32, probability: UInt32) -> UInt32
}

/// The binary arithmetic decoder shared by the cosl and cosmix context-model
/// codecs, with their common stream header.
///
/// The coder keeps 32-bit `low` and `high` bounds and a 32-bit window of the
/// stream. Before each bit, while the bounds agree in their top byte, all
/// three shift left by a byte and the next stream byte enters the window;
/// reads past the end of the stream take its first byte again. A bit with
/// probability p/256 of being 1 splits the range at
/// `low + ((high - low) * p >> 8)` (equiprobable bits at the midpoint): a
/// window at or below the split decodes 1.
///
/// Every stream opens with the decoded size as a Fibonacci code of
/// equiprobable bits, least significant first and ended by two consecutive
/// ones, followed by an equiprobable mode bit: 1 for the modelled payload,
/// 0 for raw bytes sent as eight equiprobable bits each, most significant
/// first.
struct ContextModelArithmeticDecoder: ContextModelBitCoder {
    private let source: UnsafePointer<UInt8>
    private let count: Int
    private var position = 0
    private var low: UInt32 = 0
    private var high: UInt32 = 0
    private var window: UInt32 = 0

    init(source: UnsafePointer<UInt8>, count: Int) {
        self.source = source
        self.count = count
    }

    private mutating func normalize() {
        while (low ^ high) >> 24 == 0 {
            low <<= 8
            high = high << 8 | 0xff
            window = window << 8 | UInt32(source[position < count ? position : 0])
            position += 1
        }
    }

    /// Decodes a bit that is 1 with probability `probability`/256.
    mutating func bit(probability: UInt32) -> UInt32 {
        normalize()
        let split = low &+ UInt32((UInt64(high &- low) * UInt64(probability)) >> 8)
        return take(split)
    }

    mutating func code(_ bit: UInt32, probability: UInt32) -> UInt32 {
        self.bit(probability: probability)
    }

    /// Decodes an equiprobable bit.
    mutating func evenBit() -> UInt32 {
        normalize()
        return take(low &+ (high &- low) >> 1)
    }

    private mutating func take(_ split: UInt32) -> UInt32 {
        if window <= split {
            high = split
            return 1
        }
        low = split &+ 1
        return 0
    }

    /// Reads the Fibonacci-coded decoded size.
    mutating func readSize() -> Int {
        var bits: UInt64 = 0
        for index in 0..<64 {
            bits |= UInt64(evenBit()) << UInt64(index)
            if (bits << 1) >> UInt64(index) == 3 { break }
        }
        guard bits >= 2 else { return 0 }
        var value: UInt64 = 0
        var current: UInt64 = 1
        var next: UInt64 = 2
        while true {
            if bits & 1 != 0 { value &+= current }
            (current, next) = (next, current &+ next)
            let finished = bits <= 3
            bits >>= 1
            if finished { return Int(truncatingIfNeeded: value) }
        }
    }

    /// Decodes `count` raw bytes into `destination`.
    mutating func decodeRaw(into destination: UnsafeMutablePointer<UInt8>, count: Int) {
        for index in 0..<count {
            var partial: UInt32 = 1
            while partial < 0x100 { partial = partial << 1 | evenBit() }
            destination[index] = UInt8(truncatingIfNeeded: partial)
        }
    }
}

/// The arithmetic encoder matching `ContextModelArithmeticDecoder`. Bounds
/// start at 0 and 0xffffffff; after each bit, bytes the bounds agree on are
/// emitted. The flush narrows the range to the wider side of any top-byte
/// boundary it straddles, then emits the top byte of `low` plus one.
struct ContextModelArithmeticEncoder: ContextModelBitCoder {
    private(set) var output = [UInt8]()
    private var low: UInt32 = 0
    private var high: UInt32 = 0xffff_ffff

    mutating func code(_ bit: UInt32, probability: UInt32) -> UInt32 {
        split(bit, at: low &+ UInt32((UInt64(high &- low) * UInt64(probability)) >> 8))
    }

    /// Codes an equiprobable bit.
    mutating func evenBit(_ bit: UInt32) {
        _ = split(bit, at: low &+ (high &- low) >> 1)
    }

    private mutating func split(_ bit: UInt32, at point: UInt32) -> UInt32 {
        if bit != 0 { high = point } else { low = point &+ 1 }
        normalize()
        return bit
    }

    private mutating func normalize() {
        while (low ^ high) >> 24 == 0 {
            output.append(UInt8(low >> 24))
            low <<= 8
            high = high << 8 | 0xff
        }
    }

    /// Ends the stream and returns its bytes.
    mutating func finish() -> [UInt8] {
        while (low >> 24) &+ 1 == high >> 24 {
            if high & 0xff_ffff > 0xff_ffff - low & 0xff_ffff {
                low = high & 0xff00_0000
            } else {
                high = low | 0xff_ffff
            }
            normalize()
        }
        output.append(UInt8(truncatingIfNeeded: (low >> 24) &+ 1))
        return output
    }

    /// The Fibonacci size codeword: Zeckendorf bits over 1, 2, 3, 5, ...,
    /// least significant first, with a terminating 1 above the highest term.
    static func sizeCodeword(_ size: Int) -> UInt64 {
        var terms: [UInt64] = [1, 2]
        let value = UInt64(size)
        while terms[terms.count - 1] + terms[terms.count - 2] <= value {
            terms.append(terms[terms.count - 1] + terms[terms.count - 2])
        }
        while let last = terms.last, last > value { terms.removeLast() }
        var word = UInt64(1) << UInt64(terms.count)
        var rest = value
        for index in terms.indices.reversed() where rest >= terms[index] {
            rest -= terms[index]
            word |= 1 << UInt64(index)
        }
        return word
    }

    /// Writes the size codeword and the mode bit.
    mutating func writeHeader(size: Int, modelled: Bool) {
        var word = Self.sizeCodeword(size)
        while true {
            evenBit(UInt32(word & 1))
            if word <= 1 { break }
            word >>= 1
        }
        evenBit(modelled ? 1 : 0)
    }
}

/// Golden-ratio multiplier the context models hash with.
let contextModelHashMultiplier: UInt32 = 0x9e37_79b1
