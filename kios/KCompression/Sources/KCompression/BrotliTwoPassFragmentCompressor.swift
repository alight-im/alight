/// Quality 1: two-pass fragment compression, collecting commands and literals for each 128 KiB
/// block before choosing its codes (brotli 1.0.9 `compress_fragment_two_pass.c`).
enum BrotliTwoPassFragmentCompressor {
    typealias Storage = BrotliEncoderBitStorage
    typealias Codes = BrotliPrefixCodeStorage

    static let blockSize = 1 << 17
    private static let maxDistance = BrotliEncoderConstants.maxBackwardLimit(18)

    @inline(__always)
    private static func hash(_ p: UnsafePointer<UInt8>, shift: Int, length: Int) -> Int {
        let h = (brotliLoad64(p) << UInt64((8 - length) * 8)) &* 0x1E35_A7BD
        return Int(truncatingIfNeeded: h >> UInt64(shift))
    }

    @inline(__always)
    private static func hashBytes(at offset: Int, _ v: UInt64, shift: Int, length: Int) -> Int {
        let h = ((v >> UInt64(8 * offset)) << UInt64((8 - length) * 8)) &* 0x1E35_A7BD
        return Int(truncatingIfNeeded: h >> UInt64(shift))
    }

    @inline(__always)
    private static func isMatch(_ p1: UnsafePointer<UInt8>, _ p2: UnsafePointer<UInt8>, length: Int) -> Bool {
        if brotliLoad32(p1) == brotliLoad32(p2) {
            if length == 4 { return true }
            return p1[4] == p2[4] && p1[5] == p2[5]
        }
        return false
    }

    private static func buildAndStoreCommandPrefixCode(
        _ histogram: [UInt32], depth: inout [UInt8], bits: inout [UInt16], _ storage: inout Storage
    ) {
        let pool = Codes.TreePool(capacity: 129)
        var commandDepth = [UInt8](repeating: 0, count: BrotliEncoderConstants.numCommandSymbols)
        var commandBits = [UInt16](repeating: 0, count: 64)
        histogram.withUnsafeBufferPointer { h in
            depth.withUnsafeMutableBufferPointer { d in
                BrotliHuffmanCodeConstruction.createTree(
                    h.baseAddress!, length: 64, treeLimit: 15, tree: pool.nodes, depth: d.baseAddress!)
                BrotliHuffmanCodeConstruction.createTree(
                    h.baseAddress! + 64, length: 64, treeLimit: 14, tree: pool.nodes, depth: d.baseAddress! + 64)
            }
        }
        commandDepth[0..<24] = depth[24..<48]
        commandDepth[24..<32] = depth[0..<8]
        commandDepth[32..<40] = depth[48..<56]
        commandDepth[40..<48] = depth[8..<16]
        commandDepth[48..<56] = depth[56..<64]
        commandDepth[56..<64] = depth[16..<24]
        commandDepth.withUnsafeBufferPointer { d in
            commandBits.withUnsafeMutableBufferPointer { b in
                BrotliHuffmanCodeConstruction.convertDepthsToSymbols(d.baseAddress!, length: 64, bits: b.baseAddress!)
            }
        }
        bits[0..<8] = commandBits[24..<32]
        bits[8..<16] = commandBits[40..<48]
        bits[16..<24] = commandBits[56..<64]
        bits[24..<48] = commandBits[0..<24]
        bits[48..<56] = commandBits[32..<40]
        bits[56..<64] = commandBits[48..<56]
        depth.withUnsafeBufferPointer { d in
            bits.withUnsafeMutableBufferPointer { b in
                BrotliHuffmanCodeConstruction.convertDepthsToSymbols(
                    d.baseAddress! + 64, length: 64, bits: b.baseAddress! + 64)
            }
        }
        for i in 0..<64 { commandDepth[i] = 0 }
        commandDepth[0..<8] = depth[24..<32]
        commandDepth[64..<72] = depth[32..<40]
        commandDepth[128..<136] = depth[40..<48]
        commandDepth[192..<200] = depth[48..<56]
        commandDepth[384..<392] = depth[56..<64]
        for i in 0..<8 {
            commandDepth[128 + 8 * i] = depth[i]
            commandDepth[256 + 8 * i] = depth[8 + i]
            commandDepth[448 + 8 * i] = depth[16 + i]
        }
        commandDepth.withUnsafeBufferPointer { d in
            Codes.storeHuffmanTree(d.baseAddress!, count: BrotliEncoderConstants.numCommandSymbols, pool, &storage)
        }
        depth.withUnsafeBufferPointer { d in
            Codes.storeHuffmanTree(d.baseAddress! + 64, count: 64, pool, &storage)
        }
    }

    private static func insertLength(_ insert: Int) -> UInt32 {
        if insert < 6 { return UInt32(insert) }
        if insert < 130 {
            let tail = insert - 2
            let nbits = log2Floor(tail) - 1
            let prefix = tail >> nbits
            return UInt32((nbits << 1) + prefix + 2) | UInt32(tail - (prefix << nbits)) << 8
        }
        if insert < 2114 {
            let tail = insert - 66
            let nbits = log2Floor(tail)
            return UInt32(nbits + 10) | UInt32(tail - (1 << nbits)) << 8
        }
        if insert < 6210 { return 21 | UInt32(insert - 2114) << 8 }
        if insert < 22594 { return 22 | UInt32(insert - 6210) << 8 }
        return 23 | UInt32(insert - 22594) << 8
    }

    private static func copyLength(_ copy: Int) -> UInt32 {
        if copy < 10 { return UInt32(copy + 38) }
        if copy < 134 {
            let tail = copy - 6
            let nbits = log2Floor(tail) - 1
            let prefix = tail >> nbits
            return UInt32((nbits << 1) + prefix + 44) | UInt32(tail - (prefix << nbits)) << 8
        }
        if copy < 2118 {
            let tail = copy - 70
            let nbits = log2Floor(tail)
            return UInt32(nbits + 52) | UInt32(tail - (1 << nbits)) << 8
        }
        return 63 | UInt32(truncatingIfNeeded: copy - 2118) << 8
    }

    private static func appendCopyLengthLastDistance(_ copy: Int, _ commands: inout [UInt32]) {
        if copy < 12 {
            commands.append(UInt32(copy + 20))
        } else if copy < 72 {
            let tail = copy - 8
            let nbits = log2Floor(tail) - 1
            let prefix = tail >> nbits
            commands.append(UInt32((nbits << 1) + prefix + 28) | UInt32(tail - (prefix << nbits)) << 8)
        } else if copy < 136 {
            let tail = copy - 8
            commands.append(UInt32((tail >> 5) + 54) | UInt32(tail & 31) << 8)
            commands.append(64)
        } else if copy < 2120 {
            let tail = copy - 72
            let nbits = log2Floor(tail)
            commands.append(UInt32(nbits + 52) | UInt32(tail - (1 << nbits)) << 8)
            commands.append(64)
        } else {
            commands.append(63 | UInt32(truncatingIfNeeded: copy - 2120) << 8)
            commands.append(64)
        }
    }

    private static func distance(_ distance: Int) -> UInt32 {
        let d = distance + 3
        let nbits = log2Floor(d) - 1
        let prefix = (d >> nbits) & 1
        let offset = (2 + prefix) << nbits
        return UInt32(2 * (nbits - 1) + prefix + 80) | UInt32(d - offset) << 8
    }

    private static func storeMetaBlockHeader(length: Int, uncompressed: Bool, _ storage: inout Storage) {
        var nibbles = 6
        storage.write(1, 0)
        if length <= 1 << 16 {
            nibbles = 4
        } else if length <= 1 << 20 {
            nibbles = 5
        }
        storage.write(2, nibbles - 4)
        storage.write(nibbles * 4, length - 1)
        storage.write(1, uncompressed ? 1 : 0)
    }

    /// Updates the hash table after a copy that ends at `ip` and returns the candidate for `ip`.
    @inline(__always)
    private static func rehashAfterCopy(
        _ ip: UnsafePointer<UInt8>, baseIp: UnsafePointer<UInt8>, table: UnsafeMutablePointer<Int32>, shift: Int,
        minMatch: Int, quirkyThirdHash: Bool
    ) -> UnsafePointer<UInt8> {
        let curHash: Int
        if minMatch == 4 {
            let inputBytes = brotliLoad64(ip - 3)
            curHash = hashBytes(at: 3, inputBytes, shift: shift, length: minMatch)
            var prevHash = hashBytes(at: 0, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 3)
            prevHash = hashBytes(at: 1, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 2)
            // brotli 1.0.9 hashes offset 0 again after the first copy of a match, offset 2 after later ones.
            prevHash = hashBytes(at: quirkyThirdHash ? 0 : 2, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 1)
        } else {
            var inputBytes = brotliLoad64(ip - 5)
            var prevHash = hashBytes(at: 0, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 5)
            prevHash = hashBytes(at: 1, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 4)
            prevHash = hashBytes(at: 2, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 3)
            inputBytes = brotliLoad64(ip - 2)
            curHash = hashBytes(at: 2, inputBytes, shift: shift, length: minMatch)
            prevHash = hashBytes(at: 0, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 2)
            prevHash = hashBytes(at: 1, inputBytes, shift: shift, length: minMatch)
            table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 1)
        }
        let candidate = baseIp + Int(table[curHash])
        table[curHash] = Int32(truncatingIfNeeded: ip - baseIp)
        return candidate
    }

    /// Finds the commands and literals of one block (`CreateCommands`).
    private static func createCommands(
        _ input: UnsafePointer<UInt8>, blockSize: Int, inputSize: Int, baseIp: UnsafePointer<UInt8>,
        table: UnsafeMutablePointer<Int32>, tableBits: Int, minMatch: Int, literals: inout [UInt8],
        commands: inout [UInt32]
    ) {
        var ip = input
        let shift = 64 - tableBits
        let ipEnd = input + blockSize
        var nextEmit = input
        var lastDistance = -1
        let inputMarginBytes = BrotliEncoderConstants.windowGap
        if blockSize >= inputMarginBytes {
            let lengthLimit = min(blockSize - minMatch, inputSize - inputMarginBytes)
            let ipLimit = input + lengthLimit
            ip += 1
            var nextHash = hash(ip, shift: shift, length: minMatch)
            search: while true {
                var skip: UInt32 = 32
                var nextIp = ip
                var candidate: UnsafePointer<UInt8>
                trawl: while true {
                    repeat {
                        let hashValue = nextHash
                        let bytesBetweenHashLookups = Int(skip >> 5)
                        skip += 1
                        ip = nextIp
                        nextIp = ip + bytesBetweenHashLookups
                        if nextIp > ipLimit { break search }
                        nextHash = hash(nextIp, shift: shift, length: minMatch)
                        candidate = ip - lastDistance
                        if isMatch(ip, candidate, length: minMatch) && candidate < ip {
                            table[hashValue] = Int32(truncatingIfNeeded: ip - baseIp)
                            break
                        }
                        candidate = baseIp + Int(table[hashValue])
                        table[hashValue] = Int32(truncatingIfNeeded: ip - baseIp)
                    } while !isMatch(ip, candidate, length: minMatch)
                    if ip - candidate > maxDistance { continue trawl }
                    break
                }
                do {
                    let base = ip
                    let matched = minMatch + brotliMatchLength(candidate + minMatch, ip + minMatch, limit: ipEnd - ip - minMatch)
                    let distanceValue = base - candidate
                    let insert = base - nextEmit
                    ip += matched
                    commands.append(insertLength(insert))
                    literals.append(contentsOf: UnsafeBufferPointer(start: nextEmit, count: insert))
                    if distanceValue == lastDistance {
                        commands.append(64)
                    } else {
                        commands.append(distance(distanceValue))
                        lastDistance = distanceValue
                    }
                    appendCopyLengthLastDistance(matched, &commands)
                    nextEmit = ip
                    if ip >= ipLimit { break search }
                    candidate = rehashAfterCopy(
                        ip, baseIp: baseIp, table: table, shift: shift, minMatch: minMatch, quirkyThirdHash: true)
                }
                while ip - candidate <= maxDistance && isMatch(ip, candidate, length: minMatch) {
                    let base = ip
                    let matched = minMatch + brotliMatchLength(candidate + minMatch, ip + minMatch, limit: ipEnd - ip - minMatch)
                    ip += matched
                    lastDistance = base - candidate
                    commands.append(copyLength(matched))
                    commands.append(distance(lastDistance))
                    nextEmit = ip
                    if ip >= ipLimit { break search }
                    candidate = rehashAfterCopy(
                        ip, baseIp: baseIp, table: table, shift: shift, minMatch: minMatch, quirkyThirdHash: false)
                }
                ip += 1
                nextHash = hash(ip, shift: shift, length: minMatch)
            }
        }
        if nextEmit < ipEnd {
            let insert = ipEnd - nextEmit
            commands.append(insertLength(insert))
            literals.append(contentsOf: UnsafeBufferPointer(start: nextEmit, count: insert))
        }
    }

    private static let numExtraBits: [Int] = [
        0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4,
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
        9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15, 16, 16,
        17, 17, 18, 18, 19, 19, 20, 20, 21, 21, 22, 22, 23, 23, 24, 24,
    ]

    private static let insertOffset: [Int] = [
        0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090, 2114, 6210, 22594,
    ]

    private static func storeCommands(_ literals: [UInt8], _ commands: [UInt32], _ storage: inout Storage) {
        var literalDepths = [UInt8](repeating: 0, count: 256)
        var literalBits = [UInt16](repeating: 0, count: 256)
        var literalHistogram = [UInt32](repeating: 0, count: 256)
        var commandDepths = [UInt8](repeating: 0, count: 128)
        var commandBits = [UInt16](repeating: 0, count: 128)
        var commandHistogram = [UInt32](repeating: 0, count: 128)
        for literal in literals { literalHistogram[Int(literal)] += 1 }
        let literalCount = literals.count
        literalHistogram.withUnsafeBufferPointer { h in
            literalDepths.withUnsafeMutableBufferPointer { d in
                literalBits.withUnsafeMutableBufferPointer { b in
                    Codes.buildAndStoreHuffmanTreeFast(
                        h.baseAddress!, histogramTotal: literalCount, maxBits: 8, depth: d.baseAddress!,
                        bits: b.baseAddress!, &storage)
                }
            }
        }
        for command in commands { commandHistogram[Int(command & 0xFF)] += 1 }
        commandHistogram[1] += 1
        commandHistogram[2] += 1
        commandHistogram[64] += 1
        commandHistogram[84] += 1
        buildAndStoreCommandPrefixCode(commandHistogram, depth: &commandDepths, bits: &commandBits, &storage)
        var literalIndex = 0
        for command in commands {
            let code = Int(command & 0xFF)
            let extra = command >> 8
            storage.write(Int(commandDepths[code]), UInt64(commandBits[code]))
            storage.write(numExtraBits[code], UInt64(extra))
            if code < 24 {
                let insert = insertOffset[code] + Int(extra)
                for _ in 0..<insert {
                    let literal = Int(literals[literalIndex])
                    storage.write(Int(literalDepths[literal]), UInt64(literalBits[literal]))
                    literalIndex += 1
                }
            }
        }
    }

    private static func shouldCompress(_ input: UnsafePointer<UInt8>, count: Int, numLiterals: Int) -> Bool {
        let corpusSize = Double(count)
        if Double(numLiterals) < 0.98 * corpusSize { return true }
        var literalHistogram = [UInt32](repeating: 0, count: 256)
        let maxTotalBitCost = corpusSize * 8 * 0.98 / 43
        var i = 0
        while i < count {
            literalHistogram[Int(input[i])] += 1
            i += 43
        }
        return BrotliEntropy.bitsEntropy(literalHistogram, size: 256) < maxTotalBitCost
    }

    private static func emitUncompressedMetaBlock(_ input: UnsafePointer<UInt8>, count: Int, _ storage: inout Storage) {
        storeMetaBlockHeader(length: count, uncompressed: true, &storage)
        storage.position = (storage.position + 7) & ~7
        storage.appendBytes(input, count: count)
        storage[storage.position >> 3] = 0
    }

    /// Compresses a fragment and ends the stream after the last one (`BrotliCompressFragmentTwoPass`).
    static func compress(
        _ start: UnsafePointer<UInt8>, count: Int, isLast: Bool, table: UnsafeMutablePointer<Int32>, tableSize: Int,
        _ storage: inout Storage
    ) {
        let initialPosition = storage.position
        let tableBits = log2Floor(tableSize)
        let minMatch = tableBits <= 15 ? 4 : 6
        let baseIp = start
        var input = start
        var inputSize = count
        while inputSize > 0 {
            let currentBlockSize = min(inputSize, blockSize)
            var commands = [UInt32]()
            var literals = [UInt8]()
            commands.reserveCapacity(currentBlockSize)
            literals.reserveCapacity(currentBlockSize)
            createCommands(
                input, blockSize: currentBlockSize, inputSize: inputSize, baseIp: baseIp, table: table,
                tableBits: tableBits, minMatch: minMatch, literals: &literals, commands: &commands)
            if shouldCompress(input, count: currentBlockSize, numLiterals: literals.count) {
                storeMetaBlockHeader(length: currentBlockSize, uncompressed: false, &storage)
                storage.write(13, 0)
                storeCommands(literals, commands, &storage)
            } else {
                emitUncompressedMetaBlock(input, count: currentBlockSize, &storage)
            }
            input += currentBlockSize
            inputSize -= currentBlockSize
        }
        if storage.position - initialPosition > 31 + (count << 3) {
            storage.rewind(to: initialPosition)
            emitUncompressedMetaBlock(start, count: count, &storage)
        }
        if isLast {
            storage.write(1, 1)
            storage.write(1, 1)
            storage.position = (storage.position + 7) & ~7
        }
    }
}
