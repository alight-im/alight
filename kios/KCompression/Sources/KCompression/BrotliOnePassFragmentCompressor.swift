/// Quality 0: one-pass fragment compression with an adaptive command code carried from block to
/// block (brotli 1.0.9 `compress_fragment.c`).
struct BrotliOnePassFragmentCompressor {
    typealias Storage = BrotliEncoderBitStorage
    typealias Codes = BrotliPrefixCodeStorage

    private static let maxDistance = BrotliEncoderConstants.maxBackwardLimit(18)

    /// Command depths, bits and their stored code for the next block (`cmd_depths_`, `cmd_bits_`,
    /// `cmd_code_`, `cmd_code_numbits_`).
    var commandDepth: [UInt8] = Self.defaultCommandDepths
    var commandBits: [UInt16] = Self.defaultCommandBits
    var commandCode: [UInt8] = Self.defaultCommandCode + [UInt8](repeating: 0, count: 512 - 57)
    var commandCodeBits = 448

    @inline(__always)
    private static func hash(_ p: UnsafePointer<UInt8>, shift: Int) -> Int {
        let h = (brotliLoad64(p) << 24) &* 0x1E35_A7BD
        return Int(truncatingIfNeeded: h >> UInt64(shift))
    }

    @inline(__always)
    private static func hashBytes(at offset: Int, _ v: UInt64, shift: Int) -> Int {
        let h = ((v >> UInt64(8 * offset)) << 24) &* 0x1E35_A7BD
        return Int(truncatingIfNeeded: h >> UInt64(shift))
    }

    @inline(__always)
    private static func isMatch(_ p1: UnsafePointer<UInt8>, _ p2: UnsafePointer<UInt8>) -> Bool {
        brotliLoad32(p1) == brotliLoad32(p2) && p1[4] == p2[4]
    }

    /// Stores the literal code for a block and returns the expected literal cost ratio
    /// (`BuildAndStoreLiteralPrefixCode`).
    private static func buildAndStoreLiteralPrefixCode(
        _ input: UnsafePointer<UInt8>, count: Int, depths: inout [UInt8], bits: inout [UInt16], _ storage: inout Storage
    ) -> Int {
        var histogram = [UInt32](repeating: 0, count: 256)
        var histogramTotal: Int
        if count < 1 << 15 {
            for i in 0..<count { histogram[Int(input[i])] += 1 }
            histogramTotal = count
            for i in 0..<256 {
                let adjust = 2 * min(histogram[i], 11)
                histogram[i] += adjust
                histogramTotal += Int(adjust)
            }
        } else {
            let sampleRate = 29
            var i = 0
            while i < count {
                histogram[Int(input[i])] += 1
                i += sampleRate
            }
            histogramTotal = (count + sampleRate - 1) / sampleRate
            for i in 0..<256 {
                let adjust = 1 + 2 * min(histogram[i], 11)
                histogram[i] += adjust
                histogramTotal += Int(adjust)
            }
        }
        let total = histogramTotal
        histogram.withUnsafeBufferPointer { h in
            depths.withUnsafeMutableBufferPointer { d in
                bits.withUnsafeMutableBufferPointer { b in
                    Codes.buildAndStoreHuffmanTreeFast(
                        h.baseAddress!, histogramTotal: total, maxBits: 8, depth: d.baseAddress!, bits: b.baseAddress!,
                        &storage)
                }
            }
        }
        var literalRatio = 0
        for i in 0..<256 where histogram[i] != 0 { literalRatio += Int(histogram[i]) * Int(depths[i]) }
        return literalRatio * 125 / histogramTotal
    }

    /// Builds the command code from the block's command histogram and stores it into `storage`
    /// (`BuildAndStoreCommandPrefixCode`).
    static func buildAndStoreCommandPrefixCode(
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
        commandDepth[0..<24] = depth[0..<24]
        commandDepth[24..<32] = depth[40..<48]
        commandDepth[32..<40] = depth[24..<32]
        commandDepth[40..<48] = depth[48..<56]
        commandDepth[48..<56] = depth[32..<40]
        commandDepth[56..<64] = depth[56..<64]
        commandDepth.withUnsafeBufferPointer { d in
            commandBits.withUnsafeMutableBufferPointer { b in
                BrotliHuffmanCodeConstruction.convertDepthsToSymbols(d.baseAddress!, length: 64, bits: b.baseAddress!)
            }
        }
        bits[0..<24] = commandBits[0..<24]
        bits[24..<32] = commandBits[32..<40]
        bits[32..<40] = commandBits[48..<56]
        bits[40..<48] = commandBits[24..<32]
        bits[48..<56] = commandBits[40..<48]
        bits[56..<64] = commandBits[56..<64]
        depth.withUnsafeBufferPointer { d in
            bits.withUnsafeMutableBufferPointer { b in
                BrotliHuffmanCodeConstruction.convertDepthsToSymbols(
                    d.baseAddress! + 64, length: 64, bits: b.baseAddress! + 64)
            }
        }
        for i in 0..<64 { commandDepth[i] = 0 }
        commandDepth[0..<8] = depth[0..<8]
        commandDepth[64..<72] = depth[8..<16]
        commandDepth[128..<136] = depth[16..<24]
        commandDepth[192..<200] = depth[24..<32]
        commandDepth[384..<392] = depth[32..<40]
        for i in 0..<8 {
            commandDepth[128 + 8 * i] = depth[40 + i]
            commandDepth[256 + 8 * i] = depth[48 + i]
            commandDepth[448 + 8 * i] = depth[56 + i]
        }
        commandDepth.withUnsafeBufferPointer { d in
            Codes.storeHuffmanTree(d.baseAddress!, count: BrotliEncoderConstants.numCommandSymbols, pool, &storage)
        }
        depth.withUnsafeBufferPointer { d in
            Codes.storeHuffmanTree(d.baseAddress! + 64, count: 64, pool, &storage)
        }
    }

    private struct Emitter {
        var depth: [UInt8]
        var bits: [UInt16]
        var histogram: [UInt32]

        @inline(__always)
        mutating func code(_ code: Int, _ storage: inout Storage) {
            storage.write(Int(depth[code]), UInt64(bits[code]))
            histogram[code] += 1
        }

        mutating func insertLength(_ insert: Int, _ storage: inout Storage) {
            if insert < 6 {
                code(insert + 40, &storage)
            } else if insert < 130 {
                let tail = insert - 2
                let nbits = log2Floor(tail) - 1
                let prefix = tail >> nbits
                code((nbits << 1) + prefix + 42, &storage)
                storage.write(nbits, tail - (prefix << nbits))
            } else if insert < 2114 {
                let tail = insert - 66
                let nbits = log2Floor(tail)
                code(nbits + 50, &storage)
                storage.write(nbits, tail - (1 << nbits))
            } else {
                code(61, &storage)
                storage.write(12, insert - 2114)
            }
        }

        mutating func longInsertLength(_ insert: Int, _ storage: inout Storage) {
            if insert < 22594 {
                code(62, &storage)
                storage.write(14, insert - 6210)
            } else {
                code(63, &storage)
                storage.write(24, insert - 22594)
            }
        }

        mutating func copyLength(_ copy: Int, _ storage: inout Storage) {
            if copy < 10 {
                code(copy + 14, &storage)
            } else if copy < 134 {
                let tail = copy - 6
                let nbits = log2Floor(tail) - 1
                let prefix = tail >> nbits
                code((nbits << 1) + prefix + 20, &storage)
                storage.write(nbits, tail - (prefix << nbits))
            } else if copy < 2118 {
                let tail = copy - 70
                let nbits = log2Floor(tail)
                code(nbits + 28, &storage)
                storage.write(nbits, tail - (1 << nbits))
            } else {
                code(39, &storage)
                storage.write(24, copy - 2118)
            }
        }

        mutating func copyLengthLastDistance(_ copy: Int, _ storage: inout Storage) {
            if copy < 12 {
                code(copy - 4, &storage)
            } else if copy < 72 {
                let tail = copy - 8
                let nbits = log2Floor(tail) - 1
                let prefix = tail >> nbits
                code((nbits << 1) + prefix + 4, &storage)
                storage.write(nbits, tail - (prefix << nbits))
            } else if copy < 136 {
                let tail = copy - 8
                code((tail >> 5) + 30, &storage)
                storage.write(5, tail & 31)
                code(64, &storage)
            } else if copy < 2120 {
                let tail = copy - 72
                let nbits = log2Floor(tail)
                code(nbits + 28, &storage)
                storage.write(nbits, tail - (1 << nbits))
                code(64, &storage)
            } else {
                code(39, &storage)
                storage.write(24, copy - 2120)
                code(64, &storage)
            }
        }

        mutating func distance(_ distance: Int, _ storage: inout Storage) {
            let d = distance + 3
            let nbits = log2Floor(d) - 1
            let prefix = (d >> nbits) & 1
            let offset = (2 + prefix) << nbits
            code(2 * (nbits - 1) + prefix + 80, &storage)
            storage.write(nbits, d - offset)
        }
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

    private static func shouldMergeBlock(_ data: UnsafePointer<UInt8>, count: Int, depths: [UInt8]) -> Bool {
        var histogram = [Int](repeating: 0, count: 256)
        let sampleRate = 43
        var i = 0
        while i < count {
            histogram[Int(data[i])] += 1
            i += sampleRate
        }
        let total = (count + sampleRate - 1) / sampleRate
        var r = (BrotliEntropy.fastLog2(total) + 0.5) * Double(total) + 200
        for i in 0..<256 {
            r -= Double(histogram[i]) * (Double(depths[i]) + BrotliEntropy.fastLog2(histogram[i]))
        }
        return r >= 0.0
    }

    private static func shouldUseUncompressedMode(compressed: Int, insertLength: Int, literalRatio: Int) -> Bool {
        if compressed * 50 > insertLength { return false }
        return literalRatio > 980
    }

    private static func emitUncompressedMetaBlock(
        _ begin: UnsafePointer<UInt8>, count: Int, storageStart: Int, _ storage: inout Storage
    ) {
        storage.rewind(to: storageStart)
        storeMetaBlockHeader(length: count, uncompressed: true, &storage)
        storage.position = (storage.position + 7) & ~7
        storage.appendBytes(begin, count: count)
        storage[storage.position >> 3] = 0
    }

    private static let commandHistogramSeed: [UInt32] = [
        0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 0, 0, 0, 0,
    ]

    private enum Step { case emitCommands, emitRemainder, nextBlock }

    /// Compresses one fragment (`BrotliCompressFragmentFastImpl`).
    private mutating func compressImpl(
        _ start: UnsafePointer<UInt8>, count initialCount: Int, isLast: Bool, table: UnsafeMutablePointer<Int32>,
        tableBits: Int, _ storage: inout Storage
    ) {
        let firstBlockSize = 3 << 15
        let mergeBlockSize = 1 << 16
        let inputMarginBytes = BrotliEncoderConstants.windowGap
        let minMatchLength = 5
        let shift = 64 - tableBits
        let baseIp = start
        var input = start
        var inputSize = initialCount
        var nextEmit = input
        var metablockStart = input
        var blockSize = min(inputSize, firstBlockSize)
        var totalBlockSize = blockSize
        var mlenStoragePosition = storage.position + 3
        var literalDepth = [UInt8](repeating: 0, count: 256)
        var literalBits = [UInt16](repeating: 0, count: 256)
        var emitter = Emitter(depth: commandDepth, bits: commandBits, histogram: Self.commandHistogramSeed)
        var ip = input
        var ipEnd = input
        var lastDistance = -1

        Self.storeMetaBlockHeader(length: blockSize, uncompressed: false, &storage)
        storage.write(13, 0)
        var literalRatio = Self.buildAndStoreLiteralPrefixCode(
            input, count: blockSize, depths: &literalDepth, bits: &literalBits, &storage)
        var i = 0
        while i + 7 < commandCodeBits {
            storage.write(8, Int(commandCode[i >> 3]))
            i += 8
        }
        storage.write(commandCodeBits & 7, Int(commandCode[commandCodeBits >> 3]))

        func emitLiterals(_ from: UnsafePointer<UInt8>, _ count: Int, _ storage: inout Storage) {
            for j in 0..<count {
                let literal = Int(from[j])
                storage.write(Int(literalDepth[literal]), UInt64(literalBits[literal]))
            }
        }

        var step = Step.emitCommands
        loop: while true {
            switch step {
            case .emitCommands:
                emitter.histogram = Self.commandHistogramSeed
                ip = input
                lastDistance = -1
                ipEnd = input + blockSize
                step = .emitRemainder
                guard blockSize >= inputMarginBytes else { continue loop }
                let lengthLimit = min(blockSize - minMatchLength, inputSize - inputMarginBytes)
                let ipLimit = input + lengthLimit
                ip += 1
                var nextHash = Self.hash(ip, shift: shift)
                search: while true {
                    var skip: UInt32 = 32
                    var nextIp = ip
                    var candidate: UnsafePointer<UInt8>
                    trawl: while true {
                        repeat {
                            let hash = nextHash
                            let bytesBetweenHashLookups = Int(skip >> 5)
                            skip += 1
                            ip = nextIp
                            nextIp = ip + bytesBetweenHashLookups
                            if nextIp > ipLimit { break search }
                            nextHash = Self.hash(nextIp, shift: shift)
                            candidate = ip - lastDistance
                            if Self.isMatch(ip, candidate) && candidate < ip {
                                table[hash] = Int32(truncatingIfNeeded: ip - baseIp)
                                break
                            }
                            candidate = baseIp + Int(table[hash])
                            table[hash] = Int32(truncatingIfNeeded: ip - baseIp)
                        } while !Self.isMatch(ip, candidate)
                        if ip - candidate > Self.maxDistance { continue trawl }
                        break
                    }
                    do {
                        let base = ip
                        let matched = 5 + brotliMatchLength(candidate + 5, ip + 5, limit: ipEnd - ip - 5)
                        let distance = base - candidate
                        let insert = base - nextEmit
                        ip += matched
                        if insert < 6210 {
                            emitter.insertLength(insert, &storage)
                        } else if Self.shouldUseUncompressedMode(
                            compressed: nextEmit - metablockStart, insertLength: insert, literalRatio: literalRatio)
                        {
                            Self.emitUncompressedMetaBlock(
                                metablockStart, count: base - metablockStart, storageStart: mlenStoragePosition - 3,
                                &storage)
                            inputSize -= base - input
                            input = base
                            nextEmit = input
                            step = .nextBlock
                            continue loop
                        } else {
                            emitter.longInsertLength(insert, &storage)
                        }
                        emitLiterals(nextEmit, insert, &storage)
                        if distance == lastDistance {
                            emitter.code(64, &storage)
                        } else {
                            emitter.distance(distance, &storage)
                            lastDistance = distance
                        }
                        emitter.copyLengthLastDistance(matched, &storage)
                        nextEmit = ip
                        if ip >= ipLimit { break search }
                        let inputBytes = brotliLoad64(ip - 3)
                        var prevHash = Self.hashBytes(at: 0, inputBytes, shift: shift)
                        let curHash = Self.hashBytes(at: 3, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 3)
                        prevHash = Self.hashBytes(at: 1, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 2)
                        prevHash = Self.hashBytes(at: 2, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 1)
                        candidate = baseIp + Int(table[curHash])
                        table[curHash] = Int32(truncatingIfNeeded: ip - baseIp)
                    }
                    while Self.isMatch(ip, candidate) {
                        let base = ip
                        let matched = 5 + brotliMatchLength(candidate + 5, ip + 5, limit: ipEnd - ip - 5)
                        if ip - candidate > Self.maxDistance { break }
                        ip += matched
                        lastDistance = base - candidate
                        emitter.copyLength(matched, &storage)
                        emitter.distance(lastDistance, &storage)
                        nextEmit = ip
                        if ip >= ipLimit { break search }
                        let inputBytes = brotliLoad64(ip - 3)
                        var prevHash = Self.hashBytes(at: 0, inputBytes, shift: shift)
                        let curHash = Self.hashBytes(at: 3, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 3)
                        prevHash = Self.hashBytes(at: 1, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 2)
                        prevHash = Self.hashBytes(at: 2, inputBytes, shift: shift)
                        table[prevHash] = Int32(truncatingIfNeeded: ip - baseIp - 1)
                        candidate = baseIp + Int(table[curHash])
                        table[curHash] = Int32(truncatingIfNeeded: ip - baseIp)
                    }
                    ip += 1
                    nextHash = Self.hash(ip, shift: shift)
                }
            case .emitRemainder:
                input += blockSize
                inputSize -= blockSize
                blockSize = min(inputSize, mergeBlockSize)
                if inputSize > 0 && totalBlockSize + blockSize <= 1 << 20
                    && Self.shouldMergeBlock(input, count: blockSize, depths: literalDepth)
                {
                    totalBlockSize += blockSize
                    storage.updateBits(20, UInt32(totalBlockSize - 1), at: mlenStoragePosition)
                    step = .emitCommands
                    continue loop
                }
                if nextEmit < ipEnd {
                    let insert = ipEnd - nextEmit
                    if insert < 6210 {
                        emitter.insertLength(insert, &storage)
                        emitLiterals(nextEmit, insert, &storage)
                    } else if Self.shouldUseUncompressedMode(
                        compressed: nextEmit - metablockStart, insertLength: insert, literalRatio: literalRatio)
                    {
                        Self.emitUncompressedMetaBlock(
                            metablockStart, count: ipEnd - metablockStart, storageStart: mlenStoragePosition - 3,
                            &storage)
                    } else {
                        emitter.longInsertLength(insert, &storage)
                        emitLiterals(nextEmit, insert, &storage)
                    }
                }
                nextEmit = ipEnd
                step = .nextBlock
            case .nextBlock:
                guard inputSize > 0 else { break loop }
                metablockStart = input
                blockSize = min(inputSize, firstBlockSize)
                totalBlockSize = blockSize
                mlenStoragePosition = storage.position + 3
                Self.storeMetaBlockHeader(length: blockSize, uncompressed: false, &storage)
                storage.write(13, 0)
                literalRatio = Self.buildAndStoreLiteralPrefixCode(
                    input, count: blockSize, depths: &literalDepth, bits: &literalBits, &storage)
                Self.buildAndStoreCommandPrefixCode(
                    emitter.histogram, depth: &emitter.depth, bits: &emitter.bits, &storage)
                step = .emitCommands
            }
        }
        commandDepth = emitter.depth
        commandBits = emitter.bits
        if !isLast {
            var codeStorage = Storage(capacity: 512)
            Self.buildAndStoreCommandPrefixCode(
                emitter.histogram, depth: &commandDepth, bits: &commandBits, &codeStorage)
            commandCodeBits = codeStorage.position
            for j in 0..<512 { commandCode[j] = codeStorage[j] }
        }
    }

    /// Compresses a fragment, falling back to an uncompressed meta-block when that is smaller, and
    /// ends the stream after the last one (`BrotliCompressFragmentFast`).
    mutating func compress(
        _ input: UnsafePointer<UInt8>, count: Int, isLast: Bool, table: UnsafeMutablePointer<Int32>, tableSize: Int,
        _ storage: inout Storage
    ) {
        let initialPosition = storage.position
        let tableBits = log2Floor(tableSize)
        if count == 0 {
            storage.write(1, 1)
            storage.write(1, 1)
            storage.position = (storage.position + 7) & ~7
            return
        }
        compressImpl(input, count: count, isLast: isLast, table: table, tableBits: tableBits, &storage)
        if storage.position - initialPosition > 31 + (count << 3) {
            Self.emitUncompressedMetaBlock(input, count: count, storageStart: initialPosition, &storage)
        }
        if isLast {
            storage.write(1, 1)
            storage.write(1, 1)
            storage.position = (storage.position + 7) & ~7
        }
    }

    static let defaultCommandDepths: [UInt8] = [
        0, 4, 4, 5, 6, 6, 7, 7, 7, 7, 7, 8, 8, 8, 8, 8,
        0, 0, 0, 4, 4, 4, 4, 4, 5, 5, 6, 6, 6, 6, 7, 7,
        7, 7, 10, 10, 10, 10, 10, 10, 0, 4, 4, 5, 5, 5, 6, 6,
        7, 8, 8, 9, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
        5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        6, 6, 6, 6, 6, 6, 5, 5, 5, 5, 5, 5, 4, 4, 4, 4,
        4, 4, 4, 5, 5, 5, 5, 5, 5, 6, 6, 7, 7, 7, 8, 10,
        12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
    ]

    static let defaultCommandBits: [UInt16] = [
        0, 0, 8, 9, 3, 35, 7, 71,
        39, 103, 23, 47, 175, 111, 239, 31,
        0, 0, 0, 4, 12, 2, 10, 6,
        13, 29, 11, 43, 27, 59, 87, 55,
        15, 79, 319, 831, 191, 703, 447, 959,
        0, 14, 1, 25, 5, 21, 19, 51,
        119, 159, 95, 223, 479, 991, 63, 575,
        127, 639, 383, 895, 255, 767, 511, 1023,
        14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        27, 59, 7, 39, 23, 55, 30, 1, 17, 9, 25, 5, 0, 8, 4, 12,
        2, 10, 6, 21, 13, 29, 3, 19, 11, 15, 47, 31, 95, 63, 127, 255,
        767, 2815, 1791, 3839, 511, 2559, 1535, 3583, 1023, 3071, 2047, 4095,
    ]

    static let defaultCommandCode: [UInt8] = [
        0xff, 0x77, 0xd5, 0xbf, 0xe7, 0xde, 0xea, 0x9e, 0x51, 0x5d, 0xde, 0xc6,
        0x70, 0x57, 0xbc, 0x58, 0x58, 0x58, 0xd8, 0xd8, 0x58, 0xd5, 0xcb, 0x8c,
        0xea, 0xe0, 0xc3, 0x87, 0x1f, 0x83, 0xc1, 0x60, 0x1c, 0x67, 0xb2, 0xaa,
        0x06, 0x83, 0xc1, 0x60, 0x30, 0x18, 0xcc, 0xa1, 0xce, 0x88, 0x54, 0x94,
        0x46, 0xe1, 0xb0, 0xd0, 0x4e, 0xb2, 0xf7, 0x04, 0x00,
    ]
}
