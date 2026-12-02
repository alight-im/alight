/// Writing prefix codes into the bit stream (brotli 1.0.9 `brotli_bit_stream.c`): simple and
/// complex code descriptions, the fast length-limited builder used by the fast qualities, and
/// context maps.
enum BrotliPrefixCodeStorage {
    typealias Node = BrotliHuffmanCodeConstruction.Node

    /// A node pool large enough for any brotli alphabet (`MAX_HUFFMAN_TREE_SIZE`).
    final class TreePool {
        let nodes: UnsafeMutablePointer<Node>

        init(capacity: Int = 2 * BrotliEncoderConstants.numCommandSymbols + 1) {
            nodes = .allocate(capacity: capacity)
            nodes.initialize(repeating: .sentinel, count: capacity)
        }

        deinit { nodes.deallocate() }
    }

    static func storeVarLenUint8(_ n: Int, _ storage: inout BrotliEncoderBitStorage) {
        if n == 0 {
            storage.write(1, 0)
        } else {
            let nbits = log2Floor(n)
            storage.write(1, 1)
            storage.write(3, nbits)
            storage.write(nbits, n - (1 << nbits))
        }
    }

    /// The length field of a meta-block header (`BrotliEncodeMlen`).
    static func encodeMlen(_ length: Int) -> (bits: Int, numBits: Int, nibbleBits: Int) {
        let lg = length == 1 ? 1 : log2Floor(length - 1) + 1
        let nibbles = (lg < 16 ? 16 : lg + 3) / 4
        return (length - 1, nibbles * 4, nibbles - 4)
    }

    static func storeCompressedMetaBlockHeader(isFinal: Bool, length: Int, _ storage: inout BrotliEncoderBitStorage) {
        storage.write(1, isFinal ? 1 : 0)
        if isFinal { storage.write(1, 0) }
        let mlen = encodeMlen(length)
        storage.write(2, mlen.nibbleBits)
        storage.write(mlen.numBits, mlen.bits)
        if !isFinal { storage.write(1, 0) }
    }

    static func storeUncompressedMetaBlockHeader(length: Int, _ storage: inout BrotliEncoderBitStorage) {
        storage.write(1, 0)
        let mlen = encodeMlen(length)
        storage.write(2, mlen.nibbleBits)
        storage.write(mlen.numBits, mlen.bits)
        storage.write(1, 1)
    }

    private static let storageOrder: [Int] = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    private static let codeLengthCodeSymbols: [UInt64] = [0, 7, 3, 2, 1, 15]
    private static let codeLengthCodeBitLengths: [Int] = [2, 4, 3, 2, 2, 4]

    static func storeHuffmanTreeOfHuffmanTree(
        numCodes: Int, _ codeLengthDepth: [UInt8], _ storage: inout BrotliEncoderBitStorage
    ) {
        var skipSome = 0
        var codesToStore = BrotliEncoderConstants.codeLengthCodes
        if numCodes > 1 {
            while codesToStore > 0 {
                if codeLengthDepth[storageOrder[codesToStore - 1]] != 0 { break }
                codesToStore -= 1
            }
        }
        if codeLengthDepth[storageOrder[0]] == 0 && codeLengthDepth[storageOrder[1]] == 0 {
            skipSome = 2
            if codeLengthDepth[storageOrder[2]] == 0 { skipSome = 3 }
        }
        storage.write(2, skipSome)
        var i = skipSome
        while i < codesToStore {
            let l = Int(codeLengthDepth[storageOrder[i]])
            storage.write(codeLengthCodeBitLengths[l], codeLengthCodeSymbols[l])
            i += 1
        }
    }

    /// Stores a complex prefix code given its code lengths (`BrotliStoreHuffmanTree`).
    static func storeHuffmanTree(
        _ depths: UnsafePointer<UInt8>, count num: Int, _ pool: TreePool, _ storage: inout BrotliEncoderBitStorage
    ) {
        let sequence = BrotliHuffmanCodeConstruction.writeTree(depths, length: num)
        var histogram = [UInt32](repeating: 0, count: BrotliEncoderConstants.codeLengthCodes)
        for symbol in sequence.symbols { histogram[Int(symbol)] += 1 }
        var numCodes = 0
        var code = 0
        for i in 0..<BrotliEncoderConstants.codeLengthCodes where histogram[i] != 0 {
            if numCodes == 0 {
                code = i
                numCodes = 1
            } else if numCodes == 1 {
                numCodes = 2
                break
            }
        }
        var codeLengthDepth = [UInt8](repeating: 0, count: BrotliEncoderConstants.codeLengthCodes)
        var codeLengthBits = [UInt16](repeating: 0, count: BrotliEncoderConstants.codeLengthCodes)
        histogram.withUnsafeBufferPointer { histogram in
            codeLengthDepth.withUnsafeMutableBufferPointer { depth in
                BrotliHuffmanCodeConstruction.createTree(
                    histogram.baseAddress!, length: BrotliEncoderConstants.codeLengthCodes, treeLimit: 5,
                    tree: pool.nodes, depth: depth.baseAddress!)
                codeLengthBits.withUnsafeMutableBufferPointer { bits in
                    BrotliHuffmanCodeConstruction.convertDepthsToSymbols(
                        depth.baseAddress!, length: BrotliEncoderConstants.codeLengthCodes, bits: bits.baseAddress!)
                }
            }
        }
        storeHuffmanTreeOfHuffmanTree(numCodes: numCodes, codeLengthDepth, &storage)
        if numCodes == 1 { codeLengthDepth[code] = 0 }
        for (index, symbol) in sequence.symbols.enumerated() {
            let ix = Int(symbol)
            storage.write(Int(codeLengthDepth[ix]), UInt64(codeLengthBits[ix]))
            if ix == BrotliEncoderConstants.repeatPreviousCodeLength {
                storage.write(2, UInt64(sequence.extraBits[index]))
            } else if ix == BrotliEncoderConstants.repeatZeroCodeLength {
                storage.write(3, UInt64(sequence.extraBits[index]))
            }
        }
    }

    private static func storeSimpleHuffmanTree(
        _ depths: UnsafePointer<UInt8>, symbols initial: [Int], maxBits: Int, _ storage: inout BrotliEncoderBitStorage
    ) {
        var symbols = initial
        let numSymbols = symbols.count
        storage.write(2, 1)
        storage.write(2, numSymbols - 1)
        for i in 0..<numSymbols {
            for j in (i + 1)..<max(numSymbols, i + 1) where depths[symbols[j]] < depths[symbols[i]] {
                symbols.swapAt(j, i)
            }
        }
        for i in 0..<numSymbols { storage.write(maxBits, symbols[i]) }
        if numSymbols == 4 { storage.write(1, depths[symbols[0]] == 1 ? 1 : 0) }
    }

    /// Builds and stores a prefix code for `histogram` (`BuildAndStoreHuffmanTree`).
    static func buildAndStoreHuffmanTree(
        _ histogram: UnsafePointer<UInt32>, histogramLength: Int, alphabetSize: Int, _ pool: TreePool,
        depth: UnsafeMutablePointer<UInt8>, bits: UnsafeMutablePointer<UInt16>, _ storage: inout BrotliEncoderBitStorage
    ) {
        var count = 0
        var s4 = [0, 0, 0, 0]
        for i in 0..<histogramLength where histogram[i] != 0 {
            if count < 4 {
                s4[count] = i
            } else if count > 4 {
                break
            }
            count += 1
        }
        var maxBits = 0
        var maxBitsCounter = alphabetSize - 1
        while maxBitsCounter != 0 {
            maxBitsCounter >>= 1
            maxBits += 1
        }
        if count <= 1 {
            storage.write(4, 1)
            storage.write(maxBits, s4[0])
            depth[s4[0]] = 0
            bits[s4[0]] = 0
            return
        }
        depth.update(repeating: 0, count: histogramLength)
        BrotliHuffmanCodeConstruction.createTree(
            histogram, length: histogramLength, treeLimit: 15, tree: pool.nodes, depth: depth)
        BrotliHuffmanCodeConstruction.convertDepthsToSymbols(depth, length: histogramLength, bits: bits)
        if count <= 4 {
            storeSimpleHuffmanTree(depth, symbols: Array(s4.prefix(count)), maxBits: maxBits, &storage)
        } else {
            storeHuffmanTree(depth, count: histogramLength, pool, &storage)
        }
    }

    /// Builds a 14-bit-limited code with the fast tree builder and stores it, using the static
    /// code-length code for complex codes (`BrotliBuildAndStoreHuffmanTreeFast`).
    static func buildAndStoreHuffmanTreeFast(
        _ histogram: UnsafePointer<UInt32>, histogramTotal: Int, maxBits: Int, depth: UnsafeMutablePointer<UInt8>,
        bits: UnsafeMutablePointer<UInt16>, _ storage: inout BrotliEncoderBitStorage
    ) {
        var count = 0
        var symbols = [0, 0, 0, 0]
        var length = 0
        var total = histogramTotal
        while total != 0 {
            if histogram[length] != 0 {
                if count < 4 { symbols[count] = length }
                count += 1
                total -= Int(histogram[length])
            }
            length += 1
        }
        if count <= 1 {
            storage.write(4, 1)
            storage.write(maxBits, symbols[0])
            depth[symbols[0]] = 0
            bits[symbols[0]] = 0
            return
        }
        depth.update(repeating: 0, count: length)
        let tree = UnsafeMutablePointer<Node>.allocate(capacity: 2 * length + 1)
        defer { tree.deallocate() }
        var countLimit: UInt32 = 1
        while true {
            var node = 0
            var l = length
            while l != 0 {
                l -= 1
                if histogram[l] != 0 {
                    let value = histogram[l] >= countLimit ? histogram[l] : countLimit
                    tree[node] = Node(totalCount: value, indexLeft: -1, indexRightOrValue: Int16(l))
                    node += 1
                }
            }
            let n = node
            var i = 0
            var j = n + 1
            BrotliHuffmanCodeConstruction.sortNodes(tree, count: n) { $0.totalCount < $1.totalCount }
            tree[node] = .sentinel
            node += 1
            tree[node] = .sentinel
            node += 1
            var k = n - 1
            while k > 0 {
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
                tree[node - 1].totalCount = tree[left].totalCount &+ tree[right].totalCount
                tree[node - 1].indexLeft = Int16(left)
                tree[node - 1].indexRightOrValue = Int16(right)
                tree[node] = .sentinel
                node += 1
                k -= 1
            }
            if BrotliHuffmanCodeConstruction.setDepth(2 * n - 1, tree, depth, maxDepth: 14) { break }
            countLimit &*= 2
        }
        BrotliHuffmanCodeConstruction.convertDepthsToSymbols(depth, length: length, bits: bits)
        if count <= 4 {
            storage.write(2, 1)
            storage.write(2, count - 1)
            for i in 0..<count {
                for j in (i + 1)..<max(count, i + 1) where depth[symbols[j]] < depth[symbols[i]] {
                    symbols.swapAt(j, i)
                }
            }
            for i in 0..<count { storage.write(maxBits, symbols[i]) }
            if count == 4 { storage.write(1, depth[symbols[0]] == 1 ? 1 : 0) }
        } else {
            var previousValue: UInt8 = 8
            // StoreStaticCodeLengthCode
            storage.write(40, UInt64(0x0000FF) << 32 | 0x5555_5554)
            var i = 0
            while i < length {
                let value = depth[i]
                var reps = 1
                var k = i + 1
                while k < length && depth[k] == value {
                    reps += 1
                    k += 1
                }
                i += reps
                if value == 0 {
                    storage.write(
                        Int(BrotliEncoderTables.zeroRepsDepth[reps]), BrotliEncoderTables.zeroRepsBits[reps])
                } else {
                    if previousValue != value {
                        storage.write(
                            Int(BrotliEncoderTables.codeLengthDepth[Int(value)]),
                            UInt64(BrotliEncoderTables.codeLengthBits[Int(value)]))
                        reps -= 1
                    }
                    if reps < 3 {
                        while reps != 0 {
                            reps -= 1
                            storage.write(
                                Int(BrotliEncoderTables.codeLengthDepth[Int(value)]),
                                UInt64(BrotliEncoderTables.codeLengthBits[Int(value)]))
                        }
                    } else {
                        reps -= 3
                        storage.write(
                            Int(BrotliEncoderTables.nonZeroRepsDepth[reps]), BrotliEncoderTables.nonZeroRepsBits[reps])
                    }
                    previousValue = value
                }
            }
        }
    }

    /// Move-to-front transform of a context map (`MoveToFrontTransform`).
    private static func moveToFrontTransform(_ input: [UInt32]) -> [UInt32] {
        guard let maxValue = input.max() else { return [] }
        var mtf = (0...Int(maxValue)).map { UInt8($0) }
        var output = [UInt32](repeating: 0, count: input.count)
        for (i, value) in input.enumerated() {
            let index = mtf.firstIndex(of: UInt8(value)) ?? mtf.count
            output[i] = UInt32(index)
            let moved = mtf[index]
            var j = index
            while j != 0 {
                mtf[j] = mtf[j - 1]
                j -= 1
            }
            mtf[0] = moved
        }
        return output
    }

    /// Replaces zero runs by run-length prefix symbols with 9-bit-shifted extra bits (`RunLengthCodeZeros`).
    private static func runLengthCodeZeros(_ v: inout [UInt32], maxRunLengthPrefix: inout UInt32) -> Int {
        let inSize = v.count
        var maxReps: UInt32 = 0
        var i = 0
        while i < inSize {
            var reps: UInt32 = 0
            while i < inSize && v[i] != 0 { i += 1 }
            while i < inSize && v[i] == 0 {
                reps += 1
                i += 1
            }
            maxReps = max(reps, maxReps)
        }
        var maxPrefix: UInt32 = maxReps > 0 ? UInt32(log2Floor(Int(maxReps))) : 0
        maxPrefix = min(maxPrefix, maxRunLengthPrefix)
        maxRunLengthPrefix = maxPrefix
        var outSize = 0
        i = 0
        while i < inSize {
            if v[i] != 0 {
                v[outSize] = v[i] + maxRunLengthPrefix
                i += 1
                outSize += 1
            } else {
                var reps: UInt32 = 1
                var k = i + 1
                while k < inSize && v[k] == 0 {
                    reps += 1
                    k += 1
                }
                i += Int(reps)
                while reps != 0 {
                    if reps < (2 << maxPrefix) {
                        let runLengthPrefix = UInt32(log2Floor(Int(reps)))
                        let extraBits = reps - (1 << runLengthPrefix)
                        v[outSize] = runLengthPrefix + (extraBits << 9)
                        outSize += 1
                        break
                    } else {
                        let extraBits = (UInt32(1) << maxPrefix) - 1
                        v[outSize] = maxPrefix + (extraBits << 9)
                        reps -= (2 << maxPrefix) - 1
                        outSize += 1
                    }
                }
            }
        }
        return outSize
    }

    /// Stores a context map (`EncodeContextMap`).
    static func encodeContextMap(
        _ contextMap: [UInt32], numClusters: Int, _ pool: TreePool, _ storage: inout BrotliEncoderBitStorage
    ) {
        storeVarLenUint8(numClusters - 1, &storage)
        if numClusters == 1 { return }
        var rleSymbols = moveToFrontTransform(contextMap)
        var maxRunLengthPrefix: UInt32 = 6
        let numRleSymbols = runLengthCodeZeros(&rleSymbols, maxRunLengthPrefix: &maxRunLengthPrefix)
        let alphabet = numClusters + Int(maxRunLengthPrefix)
        var histogram = [UInt32](repeating: 0, count: BrotliEncoderConstants.maxNumberOfBlockTypes + 16)
        for i in 0..<numRleSymbols { histogram[Int(rleSymbols[i] & 0x1FF)] += 1 }
        let useRle = maxRunLengthPrefix > 0
        storage.write(1, useRle ? 1 : 0)
        if useRle { storage.write(4, Int(maxRunLengthPrefix) - 1) }
        var depths = [UInt8](repeating: 0, count: histogram.count)
        var bits = [UInt16](repeating: 0, count: histogram.count)
        histogram.withUnsafeBufferPointer { h in
            depths.withUnsafeMutableBufferPointer { d in
                bits.withUnsafeMutableBufferPointer { b in
                    buildAndStoreHuffmanTree(
                        h.baseAddress!, histogramLength: alphabet, alphabetSize: alphabet, pool,
                        depth: d.baseAddress!, bits: b.baseAddress!, &storage)
                }
            }
        }
        for i in 0..<numRleSymbols {
            let symbol = Int(rleSymbols[i] & 0x1FF)
            let extra = rleSymbols[i] >> 9
            storage.write(Int(depths[symbol]), UInt64(bits[symbol]))
            if symbol > 0 && symbol <= Int(maxRunLengthPrefix) {
                storage.write(symbol, UInt64(extra))
            }
        }
        storage.write(1, 1)
    }

    /// Stores a context map that gives every block type its own run of `1 << contextBits`
    /// histograms (`StoreTrivialContextMap`).
    static func storeTrivialContextMap(
        numTypes: Int, contextBits: Int, _ pool: TreePool, _ storage: inout BrotliEncoderBitStorage
    ) {
        storeVarLenUint8(numTypes - 1, &storage)
        guard numTypes > 1 else { return }
        let repeatCode = contextBits - 1
        let repeatBits = (1 << repeatCode) - 1
        let alphabetSize = numTypes + repeatCode
        var histogram = [UInt32](repeating: 0, count: BrotliEncoderConstants.maxNumberOfBlockTypes + 16)
        var depths = [UInt8](repeating: 0, count: histogram.count)
        var bits = [UInt16](repeating: 0, count: histogram.count)
        storage.write(1, 1)
        storage.write(4, repeatCode - 1)
        histogram[repeatCode] = UInt32(numTypes)
        histogram[0] = 1
        for i in contextBits..<max(alphabetSize, contextBits) { histogram[i] = 1 }
        histogram.withUnsafeBufferPointer { h in
            depths.withUnsafeMutableBufferPointer { d in
                bits.withUnsafeMutableBufferPointer { b in
                    buildAndStoreHuffmanTree(
                        h.baseAddress!, histogramLength: alphabetSize, alphabetSize: alphabetSize, pool,
                        depth: d.baseAddress!, bits: b.baseAddress!, &storage)
                }
            }
        }
        for i in 0..<numTypes {
            let code = i == 0 ? 0 : i + contextBits - 1
            storage.write(Int(depths[code]), UInt64(bits[code]))
            storage.write(Int(depths[repeatCode]), UInt64(bits[repeatCode]))
            storage.write(repeatCode, repeatBits)
        }
        storage.write(1, 1)
    }
}
