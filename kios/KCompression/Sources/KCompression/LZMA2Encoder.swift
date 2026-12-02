/// The LZMA2 encoder of the platform's LZMA algorithm (0x306), byte for
/// byte: preset 6 (dictionary 8 MiB, lc 3, lp 0, pb 2, normal mode, nice
/// length 64, binary-tree match finder with depth 48).
///
/// Chunks hold at most 2 MiB of input and stop early once the compressed
/// bytes plus the range coder's pending bytes reach 65536 - 4097. A chunk
/// that did not shrink is stored instead (control 1 for the first chunk,
/// else 2) and the next compressed chunk resets the state (0xA0); the first
/// compressed chunk resets the dictionary and carries the properties byte
/// 0x5D (0xE0, or 0xC0 after a stored first chunk). A 0 byte ends the data.
enum LZMA2Encoder {
    static let chunkMax = 1 << 16
    static let uncompressedMax = 1 << 21
    static let loopInputMax = LZMAEncoder.optimumSize + 1

    static func encode(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        guard !input.isEmpty else { return [0] }
        var encoder = LZMAEncoder(data: Array(input) + [UInt8](repeating: 0, count: 8), count: input.count)
        var output = [UInt8]()
        var needProperties = true
        var needDictionaryReset = true
        var needStateReset = true
        var initialized = false
        while true {
            let start = encoder.finder.readPosition - encoder.finder.readAhead
            if input.count - start == 0 {
                output.append(0)
                return output
            }
            if needStateReset { encoder.reset() }
            var coder = LZMARangeEncoder()
            let limit = encoder.finder.readAhead > uncompressedMax ? 0 : start + uncompressedMax
            var position = start
            if !initialized {
                encoder.finder.skip(1)
                encoder.finder.readAhead = 0
                encoder.encodeFirstLiteral(&coder)
                initialized = true
                position = 1
            }
            while true {
                let consumed = encoder.finder.readPosition - encoder.finder.readAhead
                if consumed >= limit || coder.pendingSize >= chunkMax - loopInputMax { break }
                if encoder.finder.readPosition >= input.count && encoder.finder.readAhead == 0 { break }
                let (back, length) = encoder.nextSymbol(position: position)
                encoder.encode(&coder, back: back, length: length, position: position)
                position += length
            }
            coder.flush()
            var uncompressed = encoder.finder.readPosition - encoder.finder.readAhead - start
            let compressed = coder.bytes
            if compressed.count >= uncompressed {
                uncompressed += encoder.finder.readAhead
                encoder.finder.readAhead = 0
                output.append(needDictionaryReset ? 1 : 2)
                needDictionaryReset = false
                output.append(UInt8((uncompressed - 1) >> 8))
                output.append(UInt8((uncompressed - 1) & 0xff))
                output += input[start..<(start + uncompressed)]
                needStateReset = true
                continue
            }
            let control: UInt8 = needProperties
                ? (needDictionaryReset ? 0xe0 : 0xc0)
                : (needStateReset ? 0xa0 : 0x80)
            let size = uncompressed - 1
            output.append(control + UInt8(size >> 16))
            output.append(UInt8((size >> 8) & 0xff))
            output.append(UInt8(size & 0xff))
            output.append(UInt8((compressed.count - 1) >> 8))
            output.append(UInt8((compressed.count - 1) & 0xff))
            if needProperties { output.append(0x5d) }
            output += compressed
            needProperties = false
            needStateReset = false
            needDictionaryReset = false
        }
    }
}

/// LZMA's range encoder: 11-bit probabilities moving 1/32 toward the coded
/// bit, a 64-bit low with carry propagation through a cache byte. The range
/// is renormalized before each symbol, not after, so the last symbol's
/// pending byte shift is not yet counted when a chunk checks its size.
struct LZMARangeEncoder {
    private(set) var bytes: [UInt8] = []
    private var low: UInt64 = 0
    private var range: UInt32 = 0xffff_ffff
    private var cache: UInt8 = 0
    private var cacheSize = 1

    /// Bytes this chunk will take once flushed.
    var pendingSize: Int { bytes.count + cacheSize + 4 }

    private mutating func shiftLow() {
        if UInt32(truncatingIfNeeded: low) < 0xff00_0000 || low >> 32 != 0 {
            var carry = cache
            repeat {
                bytes.append(carry &+ UInt8(truncatingIfNeeded: low >> 32))
                carry = 0xff
                cacheSize -= 1
            } while cacheSize != 0
            cache = UInt8(truncatingIfNeeded: low >> 24)
        }
        cacheSize += 1
        low = (low & 0x00ff_ffff) << 8
    }

    private mutating func normalize() {
        if range < 1 << 24 {
            range <<= 8
            shiftLow()
        }
    }

    mutating func bit(_ probabilities: inout [UInt16], _ index: Int, _ bit: Int) {
        normalize()
        let probability = UInt32(probabilities[index])
        let bound = (range >> 11) &* probability
        if bit == 0 {
            range = bound
            probabilities[index] = UInt16(probability + ((2048 - probability) >> 5))
        } else {
            low += UInt64(bound)
            range -= bound
            probabilities[index] = UInt16(probability - (probability >> 5))
        }
    }

    mutating func direct(_ value: Int, _ count: Int) {
        for shift in stride(from: count - 1, through: 0, by: -1) {
            normalize()
            range >>= 1
            if (value >> shift) & 1 != 0 { low += UInt64(range) }
        }
    }

    mutating func tree(_ probabilities: inout [UInt16], _ base: Int, _ count: Int, _ symbol: Int) {
        var model = 1
        for shift in stride(from: count - 1, through: 0, by: -1) {
            let bit = (symbol >> shift) & 1
            self.bit(&probabilities, base + model, bit)
            model = model << 1 | bit
        }
    }

    mutating func reverseTree(_ probabilities: inout [UInt16], _ base: Int, _ count: Int, _ symbol: Int) {
        var model = 1
        var symbol = symbol
        for _ in 0..<count {
            let bit = symbol & 1
            symbol >>= 1
            self.bit(&probabilities, base + model, bit)
            model = model << 1 | bit
        }
    }

    mutating func flush() {
        normalize()
        range = 0xffff_ffff
        for _ in 0..<5 { shiftLow() }
    }
}
