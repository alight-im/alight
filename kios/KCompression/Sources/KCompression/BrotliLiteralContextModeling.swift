/// The static literal context maps qualities 5-9 choose between (brotli 1.0.9 `encode.c`:
/// `DecideOverLiteralContextModeling`, `ChooseContextMap`, `ShouldUseComplexStaticContextMap`).
enum BrotliLiteralContextModeling {
    static let continuationMap: [UInt32] = [1, 1, 2, 2] + [UInt32](repeating: 0, count: 60)
    static let simpleUTF8Map: [UInt32] = [0, 0, 1, 1] + [UInt32](repeating: 0, count: 60)
    static let complexUTF8Map: [UInt32] = [
        11, 11, 12, 12, 0, 0, 0, 0, 1, 1, 9, 9, 2, 2, 2, 2,
        1, 1, 1, 1, 8, 3, 3, 3, 1, 1, 1, 1, 2, 2, 2, 2,
        8, 4, 4, 4, 8, 7, 4, 4, 8, 0, 0, 0, 3, 3, 3, 3,
        5, 5, 10, 5, 5, 5, 10, 5, 6, 6, 6, 6, 6, 6, 6, 6,
    ]

    /// Chooses one, two or three contexts from the UTF-8 prefix bigram statistics (`ChooseContextMap`).
    private static func chooseContextMap(quality: Int, bigramHistogram: [UInt32]) -> (Int, [UInt32]?) {
        var monogramHistogram = [UInt32](repeating: 0, count: 3)
        var twoPrefixHistogram = [UInt32](repeating: 0, count: 6)
        for i in 0..<9 {
            monogramHistogram[i % 3] += bigramHistogram[i]
            twoPrefixHistogram[i % 6] += bigramHistogram[i]
        }
        var entropy = [Double](repeating: 0, count: 4)
        entropy[1] = BrotliEntropy.shannonEntropy(monogramHistogram, size: 3)
        entropy[2] = BrotliEntropy.shannonEntropy(twoPrefixHistogram, size: 3)
            + BrotliEntropy.shannonEntropy(twoPrefixHistogram, offset: 3, size: 3)
        entropy[3] = 0
        for i in 0..<3 {
            entropy[3] += BrotliEntropy.shannonEntropy(bigramHistogram, offset: 3 * i, size: 3)
        }
        let total = Int(monogramHistogram[0]) + Int(monogramHistogram[1]) + Int(monogramHistogram[2])
        entropy[0] = 1.0 / Double(total)
        entropy[1] *= entropy[0]
        entropy[2] *= entropy[0]
        entropy[3] *= entropy[0]
        if quality < 7 { entropy[3] = entropy[1] * 10 }
        if entropy[1] - entropy[2] < 0.2 && entropy[1] - entropy[3] < 0.2 {
            return (1, nil)
        } else if entropy[2] - entropy[3] < 0.02 {
            return (2, simpleUTF8Map)
        } else {
            return (3, continuationMap)
        }
    }

    /// Whether 13 contexts over the five high bits of the previous two bytes pay off for long
    /// inputs (`ShouldUseComplexStaticContextMap`).
    private static func complexStaticContextMap(
        _ input: UnsafePointer<UInt8>, start initialStart: Int, length: Int, mask: Int, sizeHint: Int
    ) -> Bool {
        guard sizeHint >= 1 << 20 else { return false }
        var start = initialStart
        let end = start + length
        var combinedHistogram = [UInt32](repeating: 0, count: 32)
        var contextHistogram = [UInt32](repeating: 0, count: 13 * 32)
        var total: UInt32 = 0
        let lut = BrotliEncoderTables.utf8ContextLookup
        while start + 64 <= end {
            let strideEnd = start + 64
            var prev2 = input[start & mask]
            var prev1 = input[(start + 1) & mask]
            for pos in (start + 2)..<strideEnd {
                let literal = input[pos & mask]
                let context = Int(complexUTF8Map[Int(lut[Int(prev1)] | lut[256 + Int(prev2)])])
                total += 1
                combinedHistogram[Int(literal >> 3)] += 1
                contextHistogram[context * 32 + Int(literal >> 3)] += 1
                prev2 = prev1
                prev1 = literal
            }
            start += 4096
        }
        var entropy = [Double](repeating: 0, count: 3)
        entropy[1] = BrotliEntropy.shannonEntropy(combinedHistogram, size: 32)
        entropy[2] = 0
        for i in 0..<13 {
            entropy[2] += BrotliEntropy.shannonEntropy(contextHistogram, offset: 32 * i, size: 32)
        }
        entropy[0] = 1.0 / Double(total)
        entropy[1] *= entropy[0]
        entropy[2] *= entropy[0]
        return !(entropy[2] > 3.0 || entropy[1] - entropy[2] < 0.2)
    }

    /// The number of literal contexts and the static map for a meta-block (`DecideOverLiteralContextModeling`).
    static func decide(
        _ input: UnsafePointer<UInt8>, start initialStart: Int, length: Int, mask: Int, quality: Int, sizeHint: Int
    ) -> (contexts: Int, map: [UInt32]?) {
        if quality < 5 || length < 64 { return (1, nil) }
        if complexStaticContextMap(input, start: initialStart, length: length, mask: mask, sizeHint: sizeHint) {
            return (13, complexUTF8Map)
        }
        var start = initialStart
        let end = start + length
        var bigramPrefixHistogram = [UInt32](repeating: 0, count: 9)
        let lut = [0, 0, 1, 2]
        while start + 64 <= end {
            let strideEnd = start + 64
            var prev = lut[Int(input[start & mask] >> 6)] * 3
            for pos in (start + 1)..<strideEnd {
                let literal = input[pos & mask]
                bigramPrefixHistogram[prev + lut[Int(literal >> 6)]] += 1
                prev = lut[Int(literal >> 6)] * 3
            }
            start += 4096
        }
        return chooseContextMap(quality: quality, bigramHistogram: bigramPrefixHistogram)
    }
}
