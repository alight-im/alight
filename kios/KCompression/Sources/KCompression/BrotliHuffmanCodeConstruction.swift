/// Huffman code construction of the brotli 1.0.9 encoder (`entropy_encode.c`): length-limited
/// code lengths, canonical bit patterns, RLE-friendly count smoothing and the run-length coding
/// of code lengths.
enum BrotliHuffmanCodeConstruction {
    /// A node of the Huffman tree pool (`HuffmanTree`).
    struct Node {
        var totalCount: UInt32
        var indexLeft: Int16
        var indexRightOrValue: Int16

        static let sentinel = Node(totalCount: .max, indexLeft: -1, indexRightOrValue: -1)
    }

    static let shellGaps = [132, 57, 23, 10, 4, 1]

    /// Sorts `count` nodes with brotli's insertion / Shell sort (`SortHuffmanTreeItems`).
    static func sortNodes(
        _ items: UnsafeMutablePointer<Node>, count n: Int, by isOrderedBefore: (Node, Node) -> Bool
    ) {
        if n < 13 {
            var i = 1
            while i < n {
                let tmp = items[i]
                var k = i
                var j = i - 1
                while isOrderedBefore(tmp, items[j]) {
                    items[k] = items[j]
                    k = j
                    if j == 0 { break }
                    j -= 1
                }
                items[k] = tmp
                i += 1
            }
            return
        }
        var g = n < 57 ? 2 : 0
        while g < 6 {
            let gap = shellGaps[g]
            var i = gap
            while i < n {
                var j = i
                let tmp = items[i]
                while j >= gap && isOrderedBefore(tmp, items[j - gap]) {
                    items[j] = items[j - gap]
                    j -= gap
                }
                items[j] = tmp
                i += 1
            }
            g += 1
        }
    }

    /// Assigns depths below node `p0`; fails when a leaf would exceed `maxDepth` (`BrotliSetDepth`).
    static func setDepth(_ p0: Int, _ pool: UnsafeMutablePointer<Node>, _ depth: UnsafeMutablePointer<UInt8>, maxDepth: Int)
        -> Bool
    {
        var stack = [Int](repeating: 0, count: 16)
        var level = 0
        var p = p0
        stack[0] = -1
        while true {
            if pool[p].indexLeft >= 0 {
                level += 1
                if level > maxDepth { return false }
                stack[level] = Int(pool[p].indexRightOrValue)
                p = Int(pool[p].indexLeft)
                continue
            } else {
                depth[Int(pool[p].indexRightOrValue)] = UInt8(level)
            }
            while level >= 0 && stack[level] == -1 { level -= 1 }
            if level < 0 { return true }
            p = stack[level]
            stack[level] = -1
        }
    }

    /// Builds depth-limited code lengths for `length` symbols (`BrotliCreateHuffmanTree`).
    /// `tree` needs room for 2 * length + 1 nodes.
    static func createTree(
        _ data: UnsafePointer<UInt32>, length: Int, treeLimit: Int, tree: UnsafeMutablePointer<Node>,
        depth: UnsafeMutablePointer<UInt8>
    ) {
        var countLimit: UInt32 = 1
        while true {
            var n = 0
            var i = length
            while i != 0 {
                i -= 1
                if data[i] != 0 {
                    tree[n] = Node(totalCount: max(data[i], countLimit), indexLeft: -1, indexRightOrValue: Int16(i))
                    n += 1
                }
            }
            if n == 1 {
                depth[Int(tree[0].indexRightOrValue)] = 1
                break
            }
            sortNodes(tree, count: n) { a, b in
                a.totalCount != b.totalCount ? a.totalCount < b.totalCount : a.indexRightOrValue > b.indexRightOrValue
            }
            tree[n] = .sentinel
            tree[n + 1] = .sentinel
            i = 0
            var j = n + 1
            var k = n - 1
            while k != 0 {
                let left: Int
                let right: Int
                if tree[i].totalCount <= tree[j].totalCount {
                    left = i
                    i += 1
                } else {
                    left = j
                    j += 1
                }
                if tree[i].totalCount <= tree[j].totalCount {
                    right = i
                    i += 1
                } else {
                    right = j
                    j += 1
                }
                let end = 2 * n - k
                tree[end].totalCount = tree[left].totalCount &+ tree[right].totalCount
                tree[end].indexLeft = Int16(left)
                tree[end].indexRightOrValue = Int16(right)
                tree[end + 1] = .sentinel
                k -= 1
            }
            if setDepth(2 * n - 1, tree, depth, maxDepth: treeLimit) { break }
            countLimit &*= 2
        }
    }

    /// Smooths a histogram so its code lengths run-length code better
    /// (`BrotliOptimizeHuffmanCountsForRle`).
    static func optimizeCountsForRle(_ fullLength: Int, _ counts: UnsafeMutablePointer<UInt32>) {
        var length = fullLength
        var nonzeroCount = 0
        for i in 0..<length where counts[i] != 0 { nonzeroCount += 1 }
        if nonzeroCount < 16 { return }
        while length != 0 && counts[length - 1] == 0 { length -= 1 }
        if length == 0 { return }
        do {
            var nonzeros = 0
            var smallestNonzero: UInt32 = 1 << 30
            for i in 0..<length where counts[i] != 0 {
                nonzeros += 1
                if smallestNonzero > counts[i] { smallestNonzero = counts[i] }
            }
            if nonzeros < 5 { return }
            if smallestNonzero < 4 {
                let zeros = length - nonzeros
                if zeros < 6 {
                    var i = 1
                    while i < length - 1 {
                        if counts[i - 1] != 0 && counts[i] == 0 && counts[i + 1] != 0 { counts[i] = 1 }
                        i += 1
                    }
                }
            }
            if nonzeros < 28 { return }
        }
        var goodForRle = [Bool](repeating: false, count: length)
        do {
            var symbol = counts[0]
            var step = 0
            for i in 0...length {
                if i == length || counts[i] != symbol {
                    if (symbol == 0 && step >= 5) || (symbol != 0 && step >= 7) {
                        for k in 0..<step { goodForRle[i - k - 1] = true }
                    }
                    step = 1
                    if i != length { symbol = counts[i] }
                } else {
                    step += 1
                }
            }
        }
        let streakLimit: UInt = 1240
        var stride: UInt = 0
        var limit: UInt = 256 * (UInt(counts[0]) + UInt(counts[1]) + UInt(counts[2])) / 3 + 420
        var sum: UInt = 0
        for i in 0...length {
            if i == length || goodForRle[i] || (i != 0 && goodForRle[i - 1])
                || (256 &* UInt(counts[i]) &- limit &+ streakLimit) >= 2 * streakLimit
            {
                if stride >= 4 || (stride >= 3 && sum == 0) {
                    var count = (sum + stride / 2) / stride
                    if count == 0 { count = 1 }
                    if sum == 0 { count = 0 }
                    for k in 0..<Int(stride) { counts[i - k - 1] = UInt32(truncatingIfNeeded: count) }
                }
                stride = 0
                sum = 0
                if i < length - 2 {
                    limit = 256 * (UInt(counts[i]) + UInt(counts[i + 1]) + UInt(counts[i + 2])) / 3 + 420
                } else if i < length {
                    limit = 256 * UInt(counts[i])
                } else {
                    limit = 0
                }
            }
            stride += 1
            if i != length {
                sum += UInt(counts[i])
                if stride >= 4 { limit = (256 * sum + stride / 2) / stride }
                if stride == 4 { limit += 120 }
            }
        }
    }

    /// Run-length coded code lengths (`BrotliWriteHuffmanTree` output): symbols 0-17 and their extra bits.
    struct CodeLengthSequence {
        var symbols: [UInt8] = []
        var extraBits: [UInt8] = []

        mutating func append(_ symbol: UInt8, _ extra: UInt8) {
            symbols.append(symbol)
            extraBits.append(extra)
        }

        mutating func reverse(from start: Int) {
            symbols[start...].reverse()
            extraBits[start...].reverse()
        }

        mutating func appendRepetitions(previousValue: UInt8, value: UInt8, repetitions initial: Int) {
            var repetitions = initial
            if previousValue != value {
                append(value, 0)
                repetitions -= 1
            }
            if repetitions == 7 {
                append(value, 0)
                repetitions -= 1
            }
            if repetitions < 3 {
                for _ in 0..<repetitions { append(value, 0) }
            } else {
                let start = symbols.count
                repetitions -= 3
                while true {
                    append(UInt8(BrotliEncoderConstants.repeatPreviousCodeLength), UInt8(repetitions & 3))
                    repetitions >>= 2
                    if repetitions == 0 { break }
                    repetitions -= 1
                }
                reverse(from: start)
            }
        }

        mutating func appendZeroRepetitions(_ initial: Int) {
            var repetitions = initial
            if repetitions == 11 {
                append(0, 0)
                repetitions -= 1
            }
            if repetitions < 3 {
                for _ in 0..<repetitions { append(0, 0) }
            } else {
                let start = symbols.count
                repetitions -= 3
                while true {
                    append(UInt8(BrotliEncoderConstants.repeatZeroCodeLength), UInt8(repetitions & 7))
                    repetitions >>= 3
                    if repetitions == 0 { break }
                    repetitions -= 1
                }
                reverse(from: start)
            }
        }
    }

    /// Decides whether runs of zero and nonzero lengths are worth run-length coding (`DecideOverRleUse`).
    static func decideOverRleUse(_ depth: UnsafePointer<UInt8>, length: Int) -> (nonZero: Bool, zero: Bool) {
        var totalRepsZero = 0
        var totalRepsNonZero = 0
        var countRepsZero = 1
        var countRepsNonZero = 1
        var i = 0
        while i < length {
            let value = depth[i]
            var reps = 1
            var k = i + 1
            while k < length && depth[k] == value {
                reps += 1
                k += 1
            }
            if reps >= 3 && value == 0 {
                totalRepsZero += reps
                countRepsZero += 1
            }
            if reps >= 4 && value != 0 {
                totalRepsNonZero += reps
                countRepsNonZero += 1
            }
            i += reps
        }
        return (totalRepsNonZero > countRepsNonZero * 2, totalRepsZero > countRepsZero * 2)
    }

    /// Run-length codes `length` code lengths (`BrotliWriteHuffmanTree`).
    static func writeTree(_ depth: UnsafePointer<UInt8>, length: Int) -> CodeLengthSequence {
        var sequence = CodeLengthSequence()
        var previousValue = BrotliEncoderConstants.initialRepeatedCodeLength
        var newLength = length
        for i in 0..<length {
            if depth[length - i - 1] == 0 { newLength -= 1 } else { break }
        }
        var useRleForNonZero = false
        var useRleForZero = false
        if length > 50 {
            (useRleForNonZero, useRleForZero) = decideOverRleUse(depth, length: newLength)
        }
        var i = 0
        while i < newLength {
            let value = depth[i]
            var reps = 1
            if (value != 0 && useRleForNonZero) || (value == 0 && useRleForZero) {
                var k = i + 1
                while k < newLength && depth[k] == value {
                    reps += 1
                    k += 1
                }
            }
            if value == 0 {
                sequence.appendZeroRepetitions(reps)
            } else {
                sequence.appendRepetitions(previousValue: previousValue, value: value, repetitions: reps)
                previousValue = value
            }
            i += reps
        }
        return sequence
    }

    private static let reverseBitsLookup: [UInt] = [
        0x00, 0x08, 0x04, 0x0C, 0x02, 0x0A, 0x06, 0x0E, 0x01, 0x09, 0x05, 0x0D, 0x03, 0x0B, 0x07, 0x0F,
    ]

    private static func reverseBits(_ numBits: Int, _ value: UInt16) -> UInt16 {
        var bits = value
        var result = reverseBitsLookup[Int(bits & 0x0F)]
        var i = 4
        while i < numBits {
            result <<= 4
            bits >>= 4
            result |= reverseBitsLookup[Int(bits & 0x0F)]
            i += 4
        }
        result >>= UInt((0 &- numBits) & 3)
        return UInt16(truncatingIfNeeded: result)
    }

    /// Canonical, bit-reversed code words for the given lengths (`BrotliConvertBitDepthsToSymbols`).
    static func convertDepthsToSymbols(_ depth: UnsafePointer<UInt8>, length: Int, bits: UnsafeMutablePointer<UInt16>) {
        var lengthCounts = [UInt16](repeating: 0, count: 16)
        var nextCode = [UInt16](repeating: 0, count: 16)
        for i in 0..<length { lengthCounts[Int(depth[i])] &+= 1 }
        lengthCounts[0] = 0
        var code = 0
        for i in 1..<16 {
            code = (code + Int(lengthCounts[i - 1])) << 1
            nextCode[i] = UInt16(truncatingIfNeeded: code)
        }
        for i in 0..<length where depth[i] != 0 {
            let d = Int(depth[i])
            bits[i] = reverseBits(d, nextCode[d])
            nextCode[d] &+= 1
        }
    }
}
