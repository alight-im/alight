/// The Huffman-tree and block-output half of the zlib deflate port
/// (`ZlibDeflateEncoder`), byte for byte: symbol tallies, tree
/// construction with zlib's heap order and depth tie-breaking, bit-length
/// limiting, the stored / static / dynamic block choice and the bit stream.
struct ZlibDeflateTrees {
    static let literals = 256
    static let lengthCodes = 29
    static let literalLengthCodes = literals + 1 + lengthCodes
    static let distanceCodes = 30
    static let bitLengthCodes = 19
    static let heapSize = 2 * literalLengthCodes + 1
    static let maxBits = 15
    static let maxBitLengthBits = 7
    static let endBlock = 256

    static let extraLengthBits = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let extraDistanceBits = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let extraBitLengthBits = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 7]
    static let bitLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// Length code (0-28) of each match length less 3, and code base lengths.
    static let (lengthCode, baseLength): ([Int], [Int]) = {
        var codeOf = [Int](repeating: 0, count: 256)
        var bases = [Int](repeating: 0, count: lengthCodes)
        var length = 0
        for code in 0..<(lengthCodes - 1) {
            bases[code] = length
            for _ in 0..<(1 << extraLengthBits[code]) {
                codeOf[length] = code
                length += 1
            }
        }
        codeOf[length - 1] = lengthCodes - 1
        return (codeOf, bases)
    }()

    /// Distance code of each distance less 1 (below 256 directly, else
    /// indexed by 256 + (distance >> 7)), and code base distances.
    static let (distanceCode, baseDistance): ([Int], [Int]) = {
        var codeOf = [Int](repeating: 0, count: 512)
        var bases = [Int](repeating: 0, count: distanceCodes)
        var distance = 0
        for code in 0..<16 {
            bases[code] = distance
            for _ in 0..<(1 << extraDistanceBits[code]) {
                codeOf[distance] = code
                distance += 1
            }
        }
        distance >>= 7
        for code in 16..<distanceCodes {
            bases[code] = distance << 7
            for _ in 0..<(1 << (extraDistanceBits[code] - 7)) {
                codeOf[256 + distance] = code
                distance += 1
            }
        }
        return (codeOf, bases)
    }()

    static func distanceCode(of distance: Int) -> Int {
        distance < 256 ? distanceCode[distance] : distanceCode[256 + (distance >> 7)]
    }

    /// The fixed literal/length and distance codes as (code, length).
    static let staticLiteralTree: [(code: Int, length: Int)] = {
        var lengths = [Int](repeating: 0, count: literalLengthCodes + 2)
        for symbol in lengths.indices {
            lengths[symbol] = symbol < 144 ? 8 : symbol < 256 ? 9 : symbol < 280 ? 7 : 8
        }
        var counts = [Int](repeating: 0, count: maxBits + 1)
        for length in lengths { counts[length] += 1 }
        let codes = canonicalCodes(lengths: lengths, maxCode: literalLengthCodes + 1, counts: counts)
        return lengths.indices.map { (codes[$0], lengths[$0]) }
    }()

    static let staticDistanceTree: [(code: Int, length: Int)] = (0..<distanceCodes).map { (reverse($0, 5), 5) }

    static func reverse(_ code: Int, _ length: Int) -> Int {
        var code = code
        var result = 0
        for _ in 0..<length {
            result = result << 1 | code & 1
            code >>= 1
        }
        return result
    }

    static func canonicalCodes(lengths: [Int], maxCode: Int, counts: [Int]) -> [Int] {
        var next = [Int](repeating: 0, count: maxBits + 1)
        var code = 0
        for bits in 1...maxBits {
            code = (code + counts[bits - 1]) << 1
            next[bits] = code
        }
        var codes = [Int](repeating: 0, count: lengths.count)
        for symbol in 0...maxCode where lengths[symbol] != 0 {
            codes[symbol] = reverse(next[lengths[symbol]], lengths[symbol])
            next[lengths[symbol]] += 1
        }
        return codes
    }

    // MARK: Block state

    /// Symbols of the current block: (distance, length - 3 or literal).
    var symbols: [(distance: Int, value: Int)] = []
    var literalFrequencies = [Int](repeating: 0, count: 2 * ZlibDeflateTrees.literalLengthCodes + 1)
    var distanceFrequencies = [Int](repeating: 0, count: 2 * ZlibDeflateTrees.distanceCodes + 1)
    private var bitLengthFrequencies = [Int](repeating: 0, count: 2 * ZlibDeflateTrees.bitLengthCodes + 1)
    private var optimalLength = 0
    private var staticLength = 0

    /// Output bytes and the pending bits (least significant first).
    var output: [UInt8] = []
    private var bitBuffer: UInt64 = 0
    private var bitCount = 0

    init() { resetBlock() }

    mutating func resetBlock() {
        for index in 0..<Self.literalLengthCodes { literalFrequencies[index] = 0 }
        for index in 0..<Self.distanceCodes { distanceFrequencies[index] = 0 }
        for index in 0..<Self.bitLengthCodes { bitLengthFrequencies[index] = 0 }
        literalFrequencies[Self.endBlock] = 1
        optimalLength = 0
        staticLength = 0
        symbols.removeAll(keepingCapacity: true)
    }

    /// Tallies a literal; true when the block is full.
    mutating func tallyLiteral(_ byte: UInt8, limit: Int) -> Bool {
        symbols.append((0, Int(byte)))
        literalFrequencies[Int(byte)] += 1
        return symbols.count == limit
    }

    /// Tallies a match; true when the block is full.
    mutating func tallyMatch(distance: Int, lengthLess3: Int, limit: Int) -> Bool {
        symbols.append((distance, lengthLess3))
        literalFrequencies[Self.lengthCode[lengthLess3] + Self.literals + 1] += 1
        distanceFrequencies[Self.distanceCode(of: distance - 1)] += 1
        return symbols.count == limit
    }

    mutating func sendBits(_ value: Int, _ count: Int) {
        bitBuffer |= UInt64(value & ((1 << count) - 1)) << UInt64(bitCount)
        bitCount += count
        while bitCount >= 8 {
            output.append(UInt8(truncatingIfNeeded: bitBuffer))
            bitBuffer >>= 8
            bitCount -= 8
        }
    }

    /// Pads to a byte boundary.
    mutating func windup() {
        if bitCount > 0 { output.append(UInt8(truncatingIfNeeded: bitBuffer)) }
        bitBuffer = 0
        bitCount = 0
    }

    /// Bits already in the buffer (zlib's bi_valid, 0-7 here).
    var pendingBits: Int { bitCount }

    mutating func storedBlock(_ bytes: ArraySlice<UInt8>, last: Bool) {
        sendBits(last ? 1 : 0, 3)
        windup()
        let length = bytes.count
        output += [UInt8(length & 0xff), UInt8(length >> 8 & 0xff), UInt8(~length & 0xff), UInt8(~length >> 8 & 0xff)]
        output += bytes
    }

    // MARK: Tree construction

    private struct Tree {
        var frequencies: [Int]
        var lengths: [Int]
        var codes: [Int]
        var parents: [Int]
        var maxCode = -1
    }

    private struct TreeDescription {
        let elements: Int
        let maxLength: Int
        let extraBits: [Int]
        let extraBase: Int
        let staticLengths: [Int]?
    }

    private var heap = [Int](repeating: 0, count: 2 * ZlibDeflateTrees.literalLengthCodes + 1)
    private var heapLength = 0
    private var heapMax = 0
    private var depth = [Int](repeating: 0, count: 2 * ZlibDeflateTrees.literalLengthCodes + 1)
    private var bitLengthCounts = [Int](repeating: 0, count: ZlibDeflateTrees.maxBits + 1)

    private func smaller(_ tree: Tree, _ n: Int, _ m: Int) -> Bool {
        tree.frequencies[n] < tree.frequencies[m] || (tree.frequencies[n] == tree.frequencies[m] && depth[n] <= depth[m])
    }

    private mutating func downHeap(_ tree: Tree, _ start: Int) {
        var k = start
        let value = heap[k]
        var j = k << 1
        while j <= heapLength {
            if j < heapLength && smaller(tree, heap[j + 1], heap[j]) { j += 1 }
            if smaller(tree, value, heap[j]) { break }
            heap[k] = heap[j]
            k = j
            j <<= 1
        }
        heap[k] = value
    }

    private mutating func buildTree(_ tree: inout Tree, _ description: TreeDescription) {
        let elements = description.elements
        heapLength = 0
        heapMax = Self.heapSize
        var maxCode = -1
        for n in 0..<elements {
            if tree.frequencies[n] != 0 {
                heapLength += 1
                heap[heapLength] = n
                maxCode = n
                depth[n] = 0
            } else {
                tree.lengths[n] = 0
            }
        }
        while heapLength < 2 {
            let node: Int
            if maxCode < 2 {
                maxCode += 1
                node = maxCode
            } else {
                node = 0
            }
            heapLength += 1
            heap[heapLength] = node
            tree.frequencies[node] = 1
            depth[node] = 0
            optimalLength -= 1
            if let lengths = description.staticLengths { staticLength -= lengths[node] }
        }
        tree.maxCode = maxCode
        for n in stride(from: heapLength / 2, through: 1, by: -1) { downHeap(tree, n) }

        var node = elements
        repeat {
            let n = heap[1]
            heap[1] = heap[heapLength]
            heapLength -= 1
            downHeap(tree, 1)
            let m = heap[1]
            heapMax -= 1
            heap[heapMax] = n
            heapMax -= 1
            heap[heapMax] = m
            tree.frequencies[node] = tree.frequencies[n] + tree.frequencies[m]
            depth[node] = max(depth[n], depth[m]) + 1
            tree.parents[n] = node
            tree.parents[m] = node
            heap[1] = node
            node += 1
            downHeap(tree, 1)
        } while heapLength >= 2
        heapMax -= 1
        heap[heapMax] = heap[1]

        generateBitLengths(&tree, description)
        tree.codes = Self.canonicalCodes(lengths: tree.lengths, maxCode: maxCode, counts: bitLengthCounts)
    }

    private mutating func generateBitLengths(_ tree: inout Tree, _ description: TreeDescription) {
        let maxLength = description.maxLength
        for bits in 0...Self.maxBits { bitLengthCounts[bits] = 0 }
        tree.lengths[heap[heapMax]] = 0
        var overflow = 0
        var h = heapMax + 1
        while h < Self.heapSize {
            let n = heap[h]
            var bits = tree.lengths[tree.parents[n]] + 1
            if bits > maxLength {
                bits = maxLength
                overflow += 1
            }
            tree.lengths[n] = bits
            h += 1
            if n > tree.maxCode { continue }
            bitLengthCounts[bits] += 1
            let extra = n >= description.extraBase ? description.extraBits[n - description.extraBase] : 0
            let frequency = tree.frequencies[n]
            optimalLength += frequency * (bits + extra)
            if let lengths = description.staticLengths { staticLength += frequency * (lengths[n] + extra) }
        }
        guard overflow > 0 else { return }
        repeat {
            var bits = maxLength - 1
            while bitLengthCounts[bits] == 0 { bits -= 1 }
            bitLengthCounts[bits] -= 1
            bitLengthCounts[bits + 1] += 2
            bitLengthCounts[maxLength] -= 1
            overflow -= 2
        } while overflow > 0
        h = Self.heapSize
        for bits in stride(from: maxLength, through: 1, by: -1) {
            var count = bitLengthCounts[bits]
            while count != 0 {
                h -= 1
                let m = heap[h]
                if m > tree.maxCode { continue }
                if tree.lengths[m] != bits {
                    optimalLength += (bits - tree.lengths[m]) * tree.frequencies[m]
                    tree.lengths[m] = bits
                }
                count -= 1
            }
        }
    }

    /// Run-length scan of a code-length table into bit-length symbol counts
    /// (`send` false) or out to the stream (`send` true).
    private mutating func scanOrSend(_ lengths: [Int], maxCode: Int, bitLengthTree: Tree?, send: Bool) {
        var previous = -1
        var next = lengths[0]
        var count = 0
        var maxCount = 7
        var minCount = 4
        if next == 0 {
            maxCount = 138
            minCount = 3
        }
        func emit(_ symbol: Int) {
            if let tree = bitLengthTree { sendBits(tree.codes[symbol], tree.lengths[symbol]) }
        }
        for n in 0...maxCode {
            let current = next
            next = n + 1 < lengths.count && n + 1 <= maxCode ? lengths[n + 1] : 0xffff
            count += 1
            if count < maxCount && current == next {
                continue
            } else if count < minCount {
                if send {
                    for _ in 0..<count { emit(current) }
                } else {
                    bitLengthFrequencies[current] += count
                }
            } else if current != 0 {
                if send {
                    if current != previous {
                        emit(current)
                        count -= 1
                    }
                    emit(16)
                    sendBits(count - 3, 2)
                } else {
                    if current != previous { bitLengthFrequencies[current] += 1 }
                    bitLengthFrequencies[16] += 1
                }
            } else if count <= 10 {
                if send {
                    emit(17)
                    sendBits(count - 3, 3)
                } else {
                    bitLengthFrequencies[17] += 1
                }
            } else {
                if send {
                    emit(18)
                    sendBits(count - 11, 7)
                } else {
                    bitLengthFrequencies[18] += 1
                }
            }
            count = 0
            previous = current
            if next == 0 {
                maxCount = 138
                minCount = 3
            } else if current == next {
                maxCount = 6
                minCount = 3
            } else {
                maxCount = 7
                minCount = 4
            }
        }
    }

    private mutating func compressBlock(literalCodes: [(code: Int, length: Int)], distanceCodes: [(code: Int, length: Int)]) {
        for symbol in symbols {
            if symbol.distance == 0 {
                let code = literalCodes[symbol.value]
                sendBits(code.code, code.length)
            } else {
                let lengthCode = Self.lengthCode[symbol.value]
                let code = literalCodes[lengthCode + Self.literals + 1]
                sendBits(code.code, code.length)
                let extra = Self.extraLengthBits[lengthCode]
                if extra != 0 { sendBits(symbol.value - Self.baseLength[lengthCode], extra) }
                let distance = symbol.distance - 1
                let distanceCode = Self.distanceCode(of: distance)
                let dcode = distanceCodes[distanceCode]
                sendBits(dcode.code, dcode.length)
                let dextra = Self.extraDistanceBits[distanceCode]
                if dextra != 0 { sendBits(distance - Self.baseDistance[distanceCode], dextra) }
            }
        }
        let end = literalCodes[Self.endBlock]
        sendBits(end.code, end.length)
    }

    /// Ends the current block (zlib's _tr_flush_block): `stored` is the
    /// window slice the block covers, nil when it is no longer available.
    mutating func flushBlock(stored: ArraySlice<UInt8>?, level: Int, last: Bool) {
        var optimalBytes: Int
        var staticBytes: Int
        var maxBitLengthIndex = 0
        var literalTree = Tree(frequencies: literalFrequencies, lengths: [Int](repeating: 0, count: 2 * Self.literalLengthCodes + 1),
                               codes: [], parents: [Int](repeating: 0, count: 2 * Self.literalLengthCodes + 1))
        var distanceTree = Tree(frequencies: distanceFrequencies, lengths: [Int](repeating: 0, count: 2 * Self.distanceCodes + 1),
                                codes: [], parents: [Int](repeating: 0, count: 2 * Self.distanceCodes + 1))
        var bitLengthTree = Tree(frequencies: [], lengths: [Int](repeating: 0, count: 2 * Self.bitLengthCodes + 1),
                                 codes: [], parents: [Int](repeating: 0, count: 2 * Self.bitLengthCodes + 1))
        if level > 0 {
            buildTree(&literalTree, TreeDescription(
                elements: Self.literalLengthCodes, maxLength: Self.maxBits, extraBits: Self.extraLengthBits,
                extraBase: Self.literals + 1, staticLengths: Self.staticLiteralTree.map(\.length)))
            buildTree(&distanceTree, TreeDescription(
                elements: Self.distanceCodes, maxLength: Self.maxBits, extraBits: Self.extraDistanceBits,
                extraBase: 0, staticLengths: Self.staticDistanceTree.map(\.length)))
            scanOrSend(literalTree.lengths, maxCode: literalTree.maxCode, bitLengthTree: nil, send: false)
            scanOrSend(distanceTree.lengths, maxCode: distanceTree.maxCode, bitLengthTree: nil, send: false)
            bitLengthTree.frequencies = bitLengthFrequencies + [Int](repeating: 0, count: Self.bitLengthCodes + 1)
            buildTree(&bitLengthTree, TreeDescription(
                elements: Self.bitLengthCodes, maxLength: Self.maxBitLengthBits, extraBits: Self.extraBitLengthBits,
                extraBase: 0, staticLengths: nil))
            maxBitLengthIndex = Self.bitLengthCodes - 1
            while maxBitLengthIndex >= 3, bitLengthTree.lengths[Self.bitLengthOrder[maxBitLengthIndex]] == 0 {
                maxBitLengthIndex -= 1
            }
            optimalLength += 3 * (maxBitLengthIndex + 1) + 5 + 5 + 4
            optimalBytes = (optimalLength + 3 + 7) >> 3
            staticBytes = (staticLength + 3 + 7) >> 3
            if staticBytes <= optimalBytes { optimalBytes = staticBytes }
        } else {
            optimalBytes = (stored?.count ?? 0) + 5
            staticBytes = optimalBytes
        }

        if let stored, stored.count + 4 <= optimalBytes {
            storedBlock(stored, last: last)
        } else if staticBytes == optimalBytes {
            sendBits(2 + (last ? 1 : 0), 3)
            compressBlock(literalCodes: Self.staticLiteralTree, distanceCodes: Self.staticDistanceTree)
        } else {
            sendBits(4 + (last ? 1 : 0), 3)
            let literalCount = literalTree.maxCode + 1
            let distanceCount = distanceTree.maxCode + 1
            sendBits(literalCount - 257, 5)
            sendBits(distanceCount - 1, 5)
            sendBits(maxBitLengthIndex + 1 - 4, 4)
            for rank in 0...maxBitLengthIndex { sendBits(bitLengthTree.lengths[Self.bitLengthOrder[rank]], 3) }
            scanOrSend(literalTree.lengths, maxCode: literalCount - 1, bitLengthTree: bitLengthTree, send: true)
            scanOrSend(distanceTree.lengths, maxCode: distanceCount - 1, bitLengthTree: bitLengthTree, send: true)
            compressBlock(
                literalCodes: (0..<literalCount).map { (literalTree.codes[$0], literalTree.lengths[$0]) }
                    + [(Int, Int)](repeating: (0, 0), count: Self.literalLengthCodes + 2 - literalCount),
                distanceCodes: (0..<distanceCount).map { (distanceTree.codes[$0], distanceTree.lengths[$0]) }
                    + [(Int, Int)](repeating: (0, 0), count: Self.distanceCodes - distanceCount))
        }
        resetBlock()
        if last { windup() }
    }
}
