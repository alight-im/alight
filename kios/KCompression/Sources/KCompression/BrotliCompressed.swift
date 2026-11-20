import Foundation

/// A canonical prefix code decoder: counts per code length plus symbols sorted by
/// (code length, symbol value). Decoding walks bit by bit, most significant bit first.
struct BrotliPrefixCode {
    var counts = [Int](repeating: 0, count: 16)
    var sorted: [Int] = []
    /// When the code has a single symbol of zero length, decoding reads no bits.
    var singleSymbol: Int? = nil

    init(codeLengths: [Int], alphabetSize: Int) {
        var nonzero: [(len: Int, sym: Int)] = []
        for symbol in 0..<min(codeLengths.count, alphabetSize) where codeLengths[symbol] > 0 {
            nonzero.append((codeLengths[symbol], symbol))
        }
        if nonzero.count == 1, nonzero[0].len == 0 {
            singleSymbol = nonzero[0].sym
            return
        }
        for entry in nonzero { counts[entry.len] += 1 }
        nonzero.sort { ($0.len, $0.sym) < ($1.len, $1.sym) }
        sorted = nonzero.map { $0.sym }
    }

    init(single symbol: Int) {
        singleSymbol = symbol
    }

    /// Decodes one symbol, reading bits in stream order. Returns nil on malformed input.
    func decode(_ reader: inout BrotliBitReader) -> Int? {
        if let singleSymbol { return singleSymbol }
        var code = 0
        var first = 0
        var index = 0
        for length in 1...15 {
            guard let bits = reader.readBits(1) else { return nil }
            code |= Int(bits)
            let count = counts[length]
            if code - first < count {
                let symbolIndex = index + (code - first)
                guard symbolIndex < sorted.count else { return nil }
                return sorted[symbolIndex]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        return nil
    }
}

/// Reading support for the compressed representation of prefix codes.
enum BrotliPrefixCodeReader {
    /// The order in which code lengths of the code-length alphabet appear.
    static let codeLengthOrder = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]

    /// Decodes one symbol of the code-length-alphabet-length code: bit sequences in stream
    /// order are 00, 01, 10, 110, 1110, 1111 mapping to lengths 0, 3, 4, 2, 1, 5.
    static func readCodeLengthCodeLength(_ reader: inout BrotliBitReader) -> Int? {
        guard let first = reader.readBits(1) else { return nil }
        if first == 0 {
            guard let second = reader.readBits(1) else { return nil }
            return second == 0 ? 0 : 3
        }
        guard let second = reader.readBits(1) else { return nil }
        if second == 0 { return 4 }
        guard let third = reader.readBits(1) else { return nil }
        if third == 0 { return 2 }
        guard let fourth = reader.readBits(1) else { return nil }
        return fourth == 0 ? 1 : 5
    }

    /// Reads a prefix code of the given alphabet size from the stream.
    static func read(_ reader: inout BrotliBitReader, alphabetSize: Int) -> BrotliPrefixCode? {
        guard let hskipOrSimple = reader.readBits(2) else { return nil }
        if hskipOrSimple == 1 {
            guard let nsymBits = reader.readBits(2) else { return nil }
            let nsym = Int(nsymBits) + 1
            var alphabetBits = 0
            while (1 << alphabetBits) < alphabetSize { alphabetBits += 1 }
            var symbols: [Int] = []
            for _ in 0..<nsym {
                guard let value = reader.readBits(alphabetBits) else { return nil }
                let symbol = Int(value)
                guard symbol < alphabetSize, !symbols.contains(symbol) else { return nil }
                symbols.append(symbol)
            }
            var lengths = [Int](repeating: 0, count: alphabetSize)
            switch nsym {
            case 1:
                return BrotliPrefixCode(single: symbols[0])
            case 2:
                lengths[symbols[0]] = 1
                lengths[symbols[1]] = 1
            case 3:
                lengths[symbols[0]] = 1
                lengths[symbols[1]] = 2
                lengths[symbols[2]] = 2
            default:
                guard let treeSelect = reader.readBits(1) else { return nil }
                if treeSelect == 0 {
                    for symbol in symbols { lengths[symbol] = 2 }
                } else {
                    lengths[symbols[0]] = 1
                    lengths[symbols[1]] = 2
                    lengths[symbols[2]] = 3
                    lengths[symbols[3]] = 3
                }
            }
            return BrotliPrefixCode(codeLengths: lengths, alphabetSize: alphabetSize)
        }

        // Complex prefix code.
        let hskip = Int(hskipOrSimple)
        var clLengths = [Int](repeating: 0, count: 18)
        var nonzeroCount = 0
        var clKraft = 0
        for orderIndex in hskip..<18 {
            // Once the Kraft sum is complete the remaining entries are implicitly zero
            // and do not appear in the stream.
            if nonzeroCount >= 2, clKraft == 32 { break }
            guard let length = readCodeLengthCodeLength(&reader) else { return nil }
            clLengths[codeLengthOrder[orderIndex]] = length
            if length > 0 {
                nonzeroCount += 1
                clKraft += 32 >> length
            }
        }
        if nonzeroCount == 0 { return nil }
        // Valid exactly when one entry is nonzero or the Kraft space filled exactly.
        guard nonzeroCount == 1 || clKraft == 32 else { return nil }
        let clCode = BrotliPrefixCode(codeLengths: clLengths, alphabetSize: 18)

        var lengths = [Int](repeating: 0, count: alphabetSize)
        var symbolIndex = 0
        // repeat state per the canonical decoding model: repeats emit
        // incrementally, so termination is re-checked after every emission
        var repeatCount = 0
        var repeatLen = 0
        var previousLength = 8
        var space = 32768
        while symbolIndex < alphabetSize, space > 0 {
            guard let clSymbol = clCode.decode(&reader) else { return nil }
            if clSymbol < 16 {
                repeatCount = 0
                lengths[symbolIndex] = clSymbol
                symbolIndex += 1
                if clSymbol != 0 {
                    previousLength = clSymbol
                    space -= 32768 >> clSymbol
                }
            } else {
                let extraBits = clSymbol == 16 ? 2 : 3
                let newLen = clSymbol == 16 ? previousLength : 0
                if repeatLen != newLen {
                    repeatCount = 0
                    repeatLen = newLen
                }
                let oldRepeat = repeatCount
                if repeatCount > 0 {
                    repeatCount = (repeatCount - 2) << extraBits
                }
                guard let delta = reader.readBits(extraBits) else { return nil }
                repeatCount += Int(delta) + 3
                let emit = repeatCount - oldRepeat
                if symbolIndex + emit > alphabetSize { return nil }
                if repeatLen != 0 {
                    space -= emit * (32768 >> repeatLen)
                }
                for _ in 0..<emit {
                    lengths[symbolIndex] = repeatLen
                    symbolIndex += 1
                }
            }
        }
        guard space == 0 else { return nil }

        var sum = 0
        var nonzeroLengths = 0
        for length in lengths where length > 0 {
            sum += 32768 >> length
            nonzeroLengths += 1
        }
        if nonzeroLengths == 0 { return nil }
        if nonzeroLengths == 1 {
            let only = lengths.firstIndex(where: { $0 > 0 })!
            return BrotliPrefixCode(single: only)
        }
        guard sum == 32768 else { return nil }
        return BrotliPrefixCode(codeLengths: lengths, alphabetSize: alphabetSize)
    }
}

/// Insert-length code parameters: extra bit count and base value per code.
enum BrotliInsertLength {
    static let extra = [0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24]
    static let base = [0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594]
}

/// Copy-length code parameters: extra bit count and base value per code.
enum BrotliCopyLength {
    static let extra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24]
    static let base = [2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326, 582, 1094, 2118]
}

/// Block-count code parameters.
enum BrotliBlockCount {
    static let extra = [2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24]
    static let base = [1, 5, 9, 13, 17, 25, 33, 41, 49, 65, 81, 97, 113, 145, 177, 209, 241, 305, 369, 497, 753, 1265, 2289, 4337, 8433, 16625]
}

/// Conversion of insert-and-copy length codes into insert and copy length codes.
enum BrotliInsertAndCopy {
    /// Cell layout: start code, insert base, copy base.
    static let cells: [(start: Int, insertBase: Int, copyBase: Int)] = [
        (0, 0, 0), (64, 0, 8), (128, 0, 0), (192, 0, 8), (256, 8, 0), (320, 8, 8),
        (384, 0, 16), (448, 16, 0), (512, 8, 16), (576, 16, 8), (640, 16, 16),
    ]

    static func decode(_ code: Int) -> (insertCode: Int, copyCode: Int, implicitDistance: Bool) {
        var cell = cells[0]
        for candidate in cells where code >= candidate.start {
            cell = candidate
        }
        let offset = code - cell.start
        return (
            insertCode: cell.insertBase + (offset >> 3),
            copyCode: cell.copyBase + (offset & 7),
            implicitDistance: code < 128
        )
    }
}

extension BrotliCodec {
    /// Reads the variable-length value encoding used for NBLTYPES and NTREES fields.
    static func readCountVLC(_ reader: inout BrotliBitReader) -> Int? {
        guard let first = reader.readBits(1) else { return nil }
        if first == 0 { return 1 }
        guard let count = reader.readBits(3) else { return nil }
        if count == 0 { return 2 }
        guard let extra = reader.readBits(Int(count)) else { return nil }
        return (1 << count) + Int(extra) + 1
    }

    /// Reads one block count: block count code plus extra bits.
    static func readBlockCount(_ reader: inout BrotliBitReader, code: BrotliPrefixCode) -> Int? {
        guard let symbol = code.decode(&reader), symbol < 26 else { return nil }
        guard let extra = reader.readBits(BrotliBlockCount.extra[symbol]) else { return nil }
        return BrotliBlockCount.base[symbol] + Int(extra)
    }

    /// Reads a context map of `size` entries with `ntrees` distinct tree indices.
    static func readContextMap(
        _ reader: inout BrotliBitReader, size: Int, ntrees: Int
    ) -> [UInt8]? {
        var rlemax = 0
        guard let firstBit = reader.readBits(1) else { return nil }
        if firstBit == 1 {
            guard let bits = reader.readBits(4) else { return nil }
            rlemax = Int(bits) + 1
        }
        guard let code = BrotliPrefixCodeReader.read(&reader, alphabetSize: ntrees + rlemax) else { return nil }
        var map = [UInt8](repeating: 0, count: size)
        var index = 0
        while index < size {
            guard let symbol = code.decode(&reader) else { return nil }
            if symbol == 0 {
                map[index] = 0
                index += 1
                continue
            }
            if symbol <= rlemax {
                guard let extra = reader.readBits(symbol) else { return nil }
                let count = (1 << symbol) + Int(extra)
                guard index + count <= size else { return nil }
                for _ in 0..<count {
                    map[index] = 0
                    index += 1
                }
                continue
            }
            map[index] = UInt8(symbol - rlemax)
            index += 1
        }
        guard let imtf = reader.readBits(1) else { return nil }
        if imtf == 1 {
            inverseMoveToFront(&map)
        }
        return map
    }

    static func inverseMoveToFront(_ values: inout [UInt8]) {
        var mtf = (0..<256).map { UInt8($0) }
        for index in values.indices {
            let position = Int(values[index])
            let value = mtf[position]
            values[index] = value
            for slot in stride(from: position, to: 0, by: -1) {
                mtf[slot] = mtf[slot - 1]
            }
            mtf[0] = value
        }
    }

    /// The per-length bit depths of the static dictionary.
    static let ndbits = [0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5]

    /// Byte offsets of each word length within the static dictionary, derived from the bit depths.
    static let doffset: [Int] = {
        var offsets = [Int](repeating: 0, count: 26)
        for length in 0..<25 {
            let words = length >= 4 ? (1 << ndbits[length]) : 0
            offsets[length + 1] = offsets[length] + length * words
        }
        return offsets
    }()

    /// Applies one of the 121 word transformations to a base dictionary word.
    static func applyTransform(_ id: Int, word: ArraySlice<UInt8>) -> [UInt8]? {
        guard id < BrotliTransforms.all.count else { return nil }
        let transform = BrotliTransforms.all[id]
        var result: [UInt8] = []
        result.append(contentsOf: transform.prefix)
        var body = Array(word)
        switch transform.kind {
        case .identity:
            break
        case .fermentFirst:
            if !body.isEmpty { ferment(&body, 0) }
        case .fermentAll:
            var position = 0
            while position < body.count {
                position += ferment(&body, position)
            }
        default:
            let name = String(describing: transform.kind)
            if name.hasPrefix("omitFirst"), let count = Int(name.dropFirst(9)) {
                body = count < body.count ? Array(body.dropFirst(count)) : []
            } else if name.hasPrefix("omitLast"), let count = Int(name.dropFirst(8)) {
                body = count < body.count ? Array(body.dropLast(count)) : []
            }
        }
        result.append(contentsOf: body)
        result.append(contentsOf: transform.suffix)
        return result
    }

    /// Uppercase-shifts one character position per the dictionary transform rules.
    /// Returns the number of positions to advance.
    @discardableResult
    static func ferment(_ word: inout [UInt8], _ position: Int) -> Int {
        if word[position] < 192 {
            if word[position] >= 97, word[position] <= 122 { word[position] ^= 32 }
            return 1
        }
        if word[position] < 224 {
            if position + 1 < word.count { word[position + 1] ^= 32 }
            return 2
        }
        if position + 2 < word.count { word[position + 2] ^= 5 }
        return 3
    }
}
