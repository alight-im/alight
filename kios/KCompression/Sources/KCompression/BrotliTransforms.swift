/// One of the 121 word transformations of the brotli static dictionary.
struct BrotliTransform {
    enum Kind {
        /// The word unchanged.
        case identity
        /// The word with its first character upper-cased.
        case fermentFirst
        /// The word with every character upper-cased.
        case fermentAll
        /// The word without its first `count` bytes (empty when it has no more than that).
        case omitFirst(Int)
        /// The word without its last `count` bytes (empty when it has no more than that).
        case omitLast(Int)
    }
    let prefix: [UInt8]
    let kind: Kind
    let suffix: [UInt8]

    /// Writes the prefix, the transformed `word` of `count` bytes and the suffix at `destination`,
    /// returning the number of bytes written: at most `prefix.count + count + suffix.count`,
    /// which the caller guarantees `destination` has room for.
    func write(_ word: UnsafePointer<UInt8>, count: Int, to destination: UnsafeMutablePointer<UInt8>) -> Int {
        var written = 0
        for byte in prefix {
            destination[written] = byte
            written += 1
        }
        var source = word
        var length = count
        switch kind {
        case .omitFirst(let omitted):
            source += min(omitted, length)
            length -= min(omitted, length)
        case .omitLast(let omitted):
            length -= min(omitted, length)
        case .identity, .fermentFirst, .fermentAll:
            break
        }
        let body = destination + written
        body.update(from: source, count: length)
        switch kind {
        case .fermentFirst:
            if length > 0 { Self.ferment(body, at: 0, count: length) }
        case .fermentAll:
            var position = 0
            while position < length {
                position += Self.ferment(body, at: position, count: length)
            }
        case .identity, .omitFirst, .omitLast:
            break
        }
        written += length
        for byte in suffix {
            destination[written] = byte
            written += 1
        }
        return written
    }

    /// Upper-cases the UTF-8 character at `position` of the `count` bytes at `word`: an ASCII
    /// lowercase letter flips bit 5, a two-byte character flips bit 5 of its second byte and a
    /// three-byte character flips bits 0 and 2 of its third; a byte past the word is left alone.
    /// Returns the number of bytes the character spans.
    @discardableResult
    private static func ferment(_ word: UnsafeMutablePointer<UInt8>, at position: Int, count: Int) -> Int {
        let lead = word[position]
        if lead < 192 {
            if lead >= 97, lead <= 122 { word[position] = lead ^ 32 }
            return 1
        }
        if lead < 224 {
            if position + 1 < count { word[position + 1] ^= 32 }
            return 2
        }
        if position + 2 < count { word[position + 2] ^= 5 }
        return 3
    }
}

enum BrotliTransforms {
    static let all: [BrotliTransform] = [
        BrotliTransform(prefix: [], kind: .identity, suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [], kind: .omitFirst(1), suffix: []),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,116,104,101,32]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: []),
        BrotliTransform(prefix: [115,32], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,111,102,32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,97,110,100,32]),
        BrotliTransform(prefix: [], kind: .omitFirst(2), suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(1), suffix: []),
        BrotliTransform(prefix: [44,32], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [44,32]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,105,110,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,116,111,32]),
        BrotliTransform(prefix: [101,32], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [34]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [46]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [34,62]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [10]),
        BrotliTransform(prefix: [], kind: .omitLast(3), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [93]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,102,111,114,32]),
        BrotliTransform(prefix: [], kind: .omitFirst(3), suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(2), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,97,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,116,104,97,116,32]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [46,32]),
        BrotliTransform(prefix: [46], kind: .identity, suffix: []),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [44,32]),
        BrotliTransform(prefix: [], kind: .omitFirst(4), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,119,105,116,104,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [39]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,102,114,111,109,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,98,121,32]),
        BrotliTransform(prefix: [], kind: .omitFirst(5), suffix: []),
        BrotliTransform(prefix: [], kind: .omitFirst(6), suffix: []),
        BrotliTransform(prefix: [32,116,104,101,32], kind: .identity, suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(4), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [46,32,84,104,101,32]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,111,110,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,97,115,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,105,115,32]),
        BrotliTransform(prefix: [], kind: .omitLast(7), suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(1), suffix: [105,110,103,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [10,9]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [58]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [46,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [101,100,32]),
        BrotliTransform(prefix: [], kind: .omitFirst(9), suffix: []),
        BrotliTransform(prefix: [], kind: .omitFirst(7), suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(6), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [40]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [44,32]),
        BrotliTransform(prefix: [], kind: .omitLast(8), suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,97,116,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [108,121,32]),
        BrotliTransform(prefix: [32,116,104,101,32], kind: .identity, suffix: [32,111,102,32]),
        BrotliTransform(prefix: [], kind: .omitLast(5), suffix: []),
        BrotliTransform(prefix: [], kind: .omitLast(9), suffix: []),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [44,32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [34]),
        BrotliTransform(prefix: [46], kind: .identity, suffix: [40]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [34,62]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [61,34]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [46]),
        BrotliTransform(prefix: [46,99,111,109,47], kind: .identity, suffix: []),
        BrotliTransform(prefix: [32,116,104,101,32], kind: .identity, suffix: [32,111,102,32,116,104,101,32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [39]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [46,32,84,104,105,115,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [44]),
        BrotliTransform(prefix: [46], kind: .identity, suffix: [32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [40]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [46]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [32,110,111,116,32]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [61,34]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [101,114,32]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [97,108,32]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: []),
        BrotliTransform(prefix: [], kind: .identity, suffix: [61,39]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [34]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [46,32]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [40]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [102,117,108,32]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [46,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [105,118,101,32]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [108,101,115,115,32]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [39]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [101,115,116,32]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [46]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [34,62]),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [61,39]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [44]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [105,122,101,32]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [46]),
        BrotliTransform(prefix: [194,160], kind: .identity, suffix: []),
        BrotliTransform(prefix: [32], kind: .identity, suffix: [44]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [61,34]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [61,34]),
        BrotliTransform(prefix: [], kind: .identity, suffix: [111,117,115,32]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [44,32]),
        BrotliTransform(prefix: [], kind: .fermentFirst, suffix: [61,39]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [44]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [61,34]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [44,32]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [44]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [40]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [46,32]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [46]),
        BrotliTransform(prefix: [], kind: .fermentAll, suffix: [61,39]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [46,32]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [61,34]),
        BrotliTransform(prefix: [32], kind: .fermentAll, suffix: [61,39]),
        BrotliTransform(prefix: [32], kind: .fermentFirst, suffix: [61,39]),
    ]
}
