/// Writing whole meta-blocks (brotli 1.0.9 `brotli_bit_stream.c`): the full block-split format of
/// qualities 4-9, the single-code formats of qualities 2 and 3, and uncompressed meta-blocks.
enum BrotliMetaBlockStorage {
    typealias Storage = BrotliEncoderBitStorage
    typealias Codes = BrotliPrefixCodeStorage

    /// Move-to-front style block type codes (`BlockTypeCodeCalculator`).
    struct BlockTypeCodeCalculator {
        var lastType = 1
        var secondLastType = 0

        mutating func next(_ type: UInt8) -> Int {
            let t = Int(type)
            let code = t == lastType + 1 ? 1 : (t == secondLastType ? 0 : t + 2)
            secondLastType = lastType
            lastType = t
            return code
        }
    }

    static func blockLengthPrefixCode(_ length: UInt32) -> Int {
        var code = length >= 177 ? (length >= 753 ? 20 : 14) : (length >= 41 ? 7 : 0)
        let ranges = BrotliEncoderConstants.blockLengthPrefixRanges
        while code < BrotliEncoderConstants.numBlockLengthSymbols - 1 && length >= ranges[code + 1].offset {
            code += 1
        }
        return code
    }

    /// Prefix codes for block switches of one category (`BlockSplitCode`).
    struct BlockSplitCode {
        var calculator = BlockTypeCodeCalculator()
        var typeDepths = [UInt8](repeating: 0, count: BrotliEncoderConstants.maxNumberOfBlockTypes + 2)
        var typeBits = [UInt16](repeating: 0, count: BrotliEncoderConstants.maxNumberOfBlockTypes + 2)
        var lengthDepths = [UInt8](repeating: 0, count: BrotliEncoderConstants.numBlockLengthSymbols)
        var lengthBits = [UInt16](repeating: 0, count: BrotliEncoderConstants.numBlockLengthSymbols)

        mutating func storeBlockSwitch(length: UInt32, type: UInt8, isFirst: Bool, _ storage: inout Storage) {
            let typeCode = calculator.next(type)
            if !isFirst { storage.write(Int(typeDepths[typeCode]), UInt64(typeBits[typeCode])) }
            let lengthCode = blockLengthPrefixCode(length)
            let range = BrotliEncoderConstants.blockLengthPrefixRanges[lengthCode]
            storage.write(Int(lengthDepths[lengthCode]), UInt64(lengthBits[lengthCode]))
            storage.write(Int(range.bits), UInt64(length - range.offset))
        }
    }

    /// Stores symbols through per-block-type prefix codes (`BlockEncoder`).
    struct BlockEncoder {
        let histogramLength: Int
        let numBlockTypes: Int
        let types: [UInt8]
        let lengths: [UInt32]
        let numBlocks: Int
        var code = BlockSplitCode()
        var blockIndex = 0
        var blockLength: Int
        var entropyIndex = 0
        var depths: [UInt8] = []
        var bits: [UInt16] = []

        init(histogramLength: Int, split: BrotliBlockSplit) {
            self.histogramLength = histogramLength
            numBlockTypes = split.numTypes
            types = split.types
            lengths = split.lengths
            numBlocks = split.numBlocks
            blockLength = split.numBlocks == 0 ? 0 : Int(split.lengths[0])
        }

        /// Stores the block-type and block-length codes and the first block switch
        /// (`BuildAndStoreBlockSplitCode`).
        mutating func buildAndStoreBlockSwitchEntropyCodes(_ pool: Codes.TreePool, _ storage: inout Storage) {
            var typeHistogram = [UInt32](repeating: 0, count: BrotliEncoderConstants.maxNumberOfBlockTypes + 2)
            var lengthHistogram = [UInt32](repeating: 0, count: BrotliEncoderConstants.numBlockLengthSymbols)
            var calculator = BlockTypeCodeCalculator()
            for i in 0..<numBlocks {
                let typeCode = calculator.next(types[i])
                if i != 0 { typeHistogram[typeCode] += 1 }
                lengthHistogram[blockLengthPrefixCode(lengths[i])] += 1
            }
            Codes.storeVarLenUint8(numBlockTypes - 1, &storage)
            guard numBlockTypes > 1 else { return }
            let typeAlphabet = numBlockTypes + 2
            typeHistogram.withUnsafeBufferPointer { h in
                code.typeDepths.withUnsafeMutableBufferPointer { d in
                    code.typeBits.withUnsafeMutableBufferPointer { b in
                        Codes.buildAndStoreHuffmanTree(
                            h.baseAddress!, histogramLength: typeAlphabet, alphabetSize: typeAlphabet, pool,
                            depth: d.baseAddress!, bits: b.baseAddress!, &storage)
                    }
                }
            }
            lengthHistogram.withUnsafeBufferPointer { h in
                code.lengthDepths.withUnsafeMutableBufferPointer { d in
                    code.lengthBits.withUnsafeMutableBufferPointer { b in
                        Codes.buildAndStoreHuffmanTree(
                            h.baseAddress!, histogramLength: BrotliEncoderConstants.numBlockLengthSymbols,
                            alphabetSize: BrotliEncoderConstants.numBlockLengthSymbols, pool,
                            depth: d.baseAddress!, bits: b.baseAddress!, &storage)
                    }
                }
            }
            code.storeBlockSwitch(length: lengths[0], type: types[0], isFirst: true, &storage)
        }

        /// Builds and stores one prefix code per histogram (`BuildAndStoreEntropyCodes`).
        mutating func buildAndStoreEntropyCodes(
            _ histograms: [BrotliHistogram], alphabetSize: Int, _ pool: Codes.TreePool, _ storage: inout Storage
        ) {
            let tableSize = histograms.count * histogramLength
            depths = [UInt8](repeating: 0, count: tableSize)
            bits = [UInt16](repeating: 0, count: tableSize)
            let length = histogramLength
            depths.withUnsafeMutableBufferPointer { d in
                bits.withUnsafeMutableBufferPointer { b in
                    for (i, histogram) in histograms.enumerated() {
                        histogram.data.withUnsafeBufferPointer { h in
                            Codes.buildAndStoreHuffmanTree(
                                h.baseAddress!, histogramLength: length, alphabetSize: alphabetSize, pool,
                                depth: d.baseAddress! + i * length, bits: b.baseAddress! + i * length, &storage)
                        }
                    }
                }
            }
        }

        private mutating func switchBlockIfNeeded(contextBits: Int?, _ storage: inout Storage) {
            guard blockLength == 0 else { return }
            blockIndex += 1
            let length = lengths[blockIndex]
            let type = types[blockIndex]
            blockLength = Int(length)
            if let contextBits {
                entropyIndex = Int(type) << contextBits
            } else {
                entropyIndex = Int(type) * histogramLength
            }
            code.storeBlockSwitch(length: length, type: type, isFirst: false, &storage)
        }

        @inline(__always)
        mutating func storeSymbol(_ symbol: Int, _ storage: inout Storage) {
            switchBlockIfNeeded(contextBits: nil, &storage)
            blockLength -= 1
            let ix = entropyIndex + symbol
            storage.write(Int(depths[ix]), UInt64(bits[ix]))
        }

        @inline(__always)
        mutating func storeSymbol(
            _ symbol: Int, context: Int, contextMap: [UInt32], contextBits: Int, _ storage: inout Storage
        ) {
            switchBlockIfNeeded(contextBits: contextBits, &storage)
            blockLength -= 1
            let histogramIndex = Int(contextMap[entropyIndex + context])
            let ix = histogramIndex * histogramLength + symbol
            storage.write(Int(depths[ix]), UInt64(bits[ix]))
        }
    }

    @inline(__always)
    static func storeCommandExtra(_ command: BrotliCommand, _ storage: inout Storage) {
        let copyLengthCode = command.copyLengthCode
        let insertCode = BrotliCommand.insertLengthCode(Int(command.insertLength))
        let copyCode = BrotliCommand.copyLengthCode(copyLengthCode)
        let insertNumExtra = BrotliCommand.insertExtra[insertCode]
        let insertExtraValue = UInt64(command.insertLength - BrotliCommand.insertBase[insertCode])
        let copyExtraValue = UInt64(UInt32(copyLengthCode) - BrotliCommand.copyBase[copyCode])
        let bits = (copyExtraValue << UInt64(insertNumExtra)) | insertExtraValue
        storage.write(Int(insertNumExtra + BrotliCommand.copyExtra[copyCode]), bits)
    }

    /// Stores a meta-block with block splits and context maps (`BrotliStoreMetaBlock`).
    static func storeMetaBlock(
        input: UnsafePointer<UInt8>, startPosition: Int, length: Int, mask: Int, previousByte: UInt8,
        secondPreviousByte: UInt8, isLast: Bool, distance: BrotliDistanceParameters,
        commands: ArraySlice<BrotliCommand>, split mb: BrotliMetaBlockSplit, _ storage: inout Storage
    ) {
        var pos = startPosition
        var prevByte = previousByte
        var prevByte2 = secondPreviousByte
        let numDistanceSymbols = Int(distance.alphabetSizeMax)
        let numEffectiveDistanceSymbols = Int(distance.alphabetSizeLimit)
        Codes.storeCompressedMetaBlockHeader(isFinal: isLast, length: length, &storage)
        let pool = Codes.TreePool()
        var literalEncoder = BlockEncoder(histogramLength: BrotliEncoderConstants.numLiteralSymbols, split: mb.literalSplit)
        var commandEncoder = BlockEncoder(histogramLength: BrotliEncoderConstants.numCommandSymbols, split: mb.commandSplit)
        var distanceEncoder = BlockEncoder(histogramLength: numEffectiveDistanceSymbols, split: mb.distanceSplit)
        literalEncoder.buildAndStoreBlockSwitchEntropyCodes(pool, &storage)
        commandEncoder.buildAndStoreBlockSwitchEntropyCodes(pool, &storage)
        distanceEncoder.buildAndStoreBlockSwitchEntropyCodes(pool, &storage)
        storage.write(2, Int(distance.postfixBits))
        storage.write(4, Int(distance.directCodes >> distance.postfixBits))
        // literal context mode: CONTEXT_UTF8
        for _ in 0..<mb.literalSplit.numTypes { storage.write(2, 2) }
        if mb.literalContextMap.isEmpty {
            Codes.storeTrivialContextMap(
                numTypes: mb.literalHistograms.count, contextBits: BrotliEncoderConstants.literalContextBits, pool,
                &storage)
        } else {
            Codes.encodeContextMap(mb.literalContextMap, numClusters: mb.literalHistograms.count, pool, &storage)
        }
        if mb.distanceContextMap.isEmpty {
            Codes.storeTrivialContextMap(
                numTypes: mb.distanceHistograms.count, contextBits: BrotliEncoderConstants.distanceContextBits, pool,
                &storage)
        } else {
            Codes.encodeContextMap(mb.distanceContextMap, numClusters: mb.distanceHistograms.count, pool, &storage)
        }
        literalEncoder.buildAndStoreEntropyCodes(
            mb.literalHistograms, alphabetSize: BrotliEncoderConstants.numLiteralSymbols, pool, &storage)
        commandEncoder.buildAndStoreEntropyCodes(
            mb.commandHistograms, alphabetSize: BrotliEncoderConstants.numCommandSymbols, pool, &storage)
        distanceEncoder.buildAndStoreEntropyCodes(
            mb.distanceHistograms, alphabetSize: numDistanceSymbols, pool, &storage)
        let lut = BrotliEncoderTables.utf8ContextLookup
        let literalContextMap = mb.literalContextMap
        let distanceContextMap = mb.distanceContextMap
        for command in commands {
            commandEncoder.storeSymbol(Int(command.commandPrefix), &storage)
            storeCommandExtra(command, &storage)
            if literalContextMap.isEmpty {
                for _ in 0..<Int(command.insertLength) {
                    literalEncoder.storeSymbol(Int(input[pos & mask]), &storage)
                    pos += 1
                }
            } else {
                for _ in 0..<Int(command.insertLength) {
                    let context = Int(lut[Int(prevByte)] | lut[256 + Int(prevByte2)])
                    let literal = input[pos & mask]
                    literalEncoder.storeSymbol(
                        Int(literal), context: context, contextMap: literalContextMap,
                        contextBits: BrotliEncoderConstants.literalContextBits, &storage)
                    prevByte2 = prevByte
                    prevByte = literal
                    pos += 1
                }
            }
            pos += command.copyLengthValue
            if command.copyLengthValue != 0 {
                prevByte2 = input[(pos - 2) & mask]
                prevByte = input[(pos - 1) & mask]
                if command.commandPrefix >= 128 {
                    let distanceCode = Int(command.distancePrefix & 0x3FF)
                    let distanceNumExtra = Int(command.distancePrefix >> 10)
                    if distanceContextMap.isEmpty {
                        distanceEncoder.storeSymbol(distanceCode, &storage)
                    } else {
                        distanceEncoder.storeSymbol(
                            distanceCode, context: command.distanceContext, contextMap: distanceContextMap,
                            contextBits: BrotliEncoderConstants.distanceContextBits, &storage)
                    }
                    storage.write(distanceNumExtra, UInt64(command.distanceExtra))
                }
            }
        }
        if isLast { storage.jumpToByteBoundary() }
    }

    private static func buildHistograms(
        input: UnsafePointer<UInt8>, startPosition: Int, mask: Int, commands: ArraySlice<BrotliCommand>,
        literals: inout BrotliHistogram, commandHistogram: inout BrotliHistogram, distances: inout BrotliHistogram
    ) {
        var pos = startPosition
        for command in commands {
            commandHistogram.add(Int(command.commandPrefix))
            for _ in 0..<Int(command.insertLength) {
                literals.add(Int(input[pos & mask]))
                pos += 1
            }
            pos += command.copyLengthValue
            if command.copyLengthValue != 0 && command.commandPrefix >= 128 {
                distances.add(Int(command.distancePrefix & 0x3FF))
            }
        }
    }

    private static func storeDataWithHuffmanCodes(
        input: UnsafePointer<UInt8>, startPosition: Int, mask: Int, commands: ArraySlice<BrotliCommand>,
        literalDepth: [UInt8], literalBits: [UInt16], commandDepth: [UInt8], commandBits: [UInt16],
        distanceDepth: [UInt8], distanceBits: [UInt16], _ storage: inout Storage
    ) {
        var pos = startPosition
        for command in commands {
            let commandCode = Int(command.commandPrefix)
            storage.write(Int(commandDepth[commandCode]), UInt64(commandBits[commandCode]))
            storeCommandExtra(command, &storage)
            for _ in 0..<Int(command.insertLength) {
                let literal = Int(input[pos & mask])
                storage.write(Int(literalDepth[literal]), UInt64(literalBits[literal]))
                pos += 1
            }
            pos += command.copyLengthValue
            if command.copyLengthValue != 0 && command.commandPrefix >= 128 {
                let distanceCode = Int(command.distancePrefix & 0x3FF)
                storage.write(Int(distanceDepth[distanceCode]), UInt64(distanceBits[distanceCode]))
                storage.write(Int(command.distancePrefix >> 10), UInt64(command.distanceExtra))
            }
        }
    }

    /// Builds a prefix code for each of `histogram`'s categories with `build` writing into fresh tables.
    private static func buildCode(
        _ histogram: [UInt32], depthCount: Int, _ build: (UnsafePointer<UInt32>, UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<UInt16>) -> Void
    ) -> ([UInt8], [UInt16]) {
        var depth = [UInt8](repeating: 0, count: depthCount)
        var bits = [UInt16](repeating: 0, count: depthCount)
        histogram.withUnsafeBufferPointer { h in
            depth.withUnsafeMutableBufferPointer { d in
                bits.withUnsafeMutableBufferPointer { b in build(h.baseAddress!, d.baseAddress!, b.baseAddress!) }
            }
        }
        return (depth, bits)
    }

    /// Stores a meta-block with one prefix code per category (`BrotliStoreMetaBlockTrivial`).
    static func storeMetaBlockTrivial(
        input: UnsafePointer<UInt8>, startPosition: Int, length: Int, mask: Int, isLast: Bool,
        distance: BrotliDistanceParameters, commands: ArraySlice<BrotliCommand>, _ storage: inout Storage
    ) {
        Codes.storeCompressedMetaBlockHeader(isFinal: isLast, length: length, &storage)
        var literals = BrotliHistogram(size: BrotliEncoderConstants.numLiteralSymbols)
        var commandHistogram = BrotliHistogram(size: BrotliEncoderConstants.numCommandSymbols)
        var distances = BrotliHistogram(size: BrotliEncoderConstants.numHistogramDistanceSymbols)
        buildHistograms(
            input: input, startPosition: startPosition, mask: mask, commands: commands, literals: &literals,
            commandHistogram: &commandHistogram, distances: &distances)
        storage.write(13, 0)
        let pool = Codes.TreePool()
        let (literalDepth, literalBits) = buildCode(literals.data, depthCount: 256) { h, d, b in
            Codes.buildAndStoreHuffmanTree(
                h, histogramLength: 256, alphabetSize: 256, pool, depth: d, bits: b, &storage)
        }
        let (commandDepth, commandBits) = buildCode(commandHistogram.data, depthCount: 704) { h, d, b in
            Codes.buildAndStoreHuffmanTree(
                h, histogramLength: 704, alphabetSize: 704, pool, depth: d, bits: b, &storage)
        }
        let simpleSize = BrotliEncoderConstants.maxSimpleDistanceAlphabetSize
        let (distanceDepth, distanceBits) = buildCode(distances.data, depthCount: simpleSize) { h, d, b in
            Codes.buildAndStoreHuffmanTree(
                h, histogramLength: simpleSize, alphabetSize: Int(distance.alphabetSizeMax), pool, depth: d, bits: b,
                &storage)
        }
        storeDataWithHuffmanCodes(
            input: input, startPosition: startPosition, mask: mask, commands: commands, literalDepth: literalDepth,
            literalBits: literalBits, commandDepth: commandDepth, commandBits: commandBits, distanceDepth: distanceDepth,
            distanceBits: distanceBits, &storage)
        if isLast { storage.jumpToByteBoundary() }
    }

    /// Stores a meta-block with fast-built codes, or the static command and distance codes when it
    /// has at most 128 commands (`BrotliStoreMetaBlockFast`).
    static func storeMetaBlockFast(
        input: UnsafePointer<UInt8>, startPosition: Int, length: Int, mask: Int, isLast: Bool,
        distance: BrotliDistanceParameters, commands: ArraySlice<BrotliCommand>, _ storage: inout Storage
    ) {
        let numDistanceSymbols = Int(distance.alphabetSizeMax)
        let distanceAlphabetBits = log2Floor(numDistanceSymbols - 1) + 1
        Codes.storeCompressedMetaBlockHeader(isFinal: isLast, length: length, &storage)
        storage.write(13, 0)
        if commands.count <= 128 {
            var histogram = [UInt32](repeating: 0, count: 256)
            var pos = startPosition
            var numLiterals = 0
            for command in commands {
                for _ in 0..<Int(command.insertLength) {
                    histogram[Int(input[pos & mask])] += 1
                    pos += 1
                }
                numLiterals += Int(command.insertLength)
                pos += command.copyLengthValue
            }
            let (literalDepth, literalBits) = buildCode(histogram, depthCount: 256) { h, d, b in
                Codes.buildAndStoreHuffmanTreeFast(
                    h, histogramTotal: numLiterals, maxBits: 8, depth: d, bits: b, &storage)
            }
            // StoreStaticCommandHuffmanTree, StoreStaticDistanceHuffmanTree
            storage.write(56, UInt64(0x926244) << 32 | 0x1630_7003)
            storage.write(3, 0)
            storage.write(28, 0x0369_DC03)
            storeDataWithHuffmanCodes(
                input: input, startPosition: startPosition, mask: mask, commands: commands,
                literalDepth: literalDepth, literalBits: literalBits,
                commandDepth: BrotliEncoderTables.staticCommandCodeDepth,
                commandBits: BrotliEncoderTables.staticCommandCodeBits,
                distanceDepth: BrotliEncoderTables.staticDistanceCodeDepth,
                distanceBits: BrotliEncoderTables.staticDistanceCodeBits, &storage)
        } else {
            var literals = BrotliHistogram(size: BrotliEncoderConstants.numLiteralSymbols)
            var commandHistogram = BrotliHistogram(size: BrotliEncoderConstants.numCommandSymbols)
            var distances = BrotliHistogram(size: BrotliEncoderConstants.numHistogramDistanceSymbols)
            buildHistograms(
                input: input, startPosition: startPosition, mask: mask, commands: commands, literals: &literals,
                commandHistogram: &commandHistogram, distances: &distances)
            let (literalDepth, literalBits) = buildCode(literals.data, depthCount: 256) { h, d, b in
                Codes.buildAndStoreHuffmanTreeFast(
                    h, histogramTotal: literals.totalCount, maxBits: 8, depth: d, bits: b, &storage)
            }
            let (commandDepth, commandBits) = buildCode(commandHistogram.data, depthCount: 704) { h, d, b in
                Codes.buildAndStoreHuffmanTreeFast(
                    h, histogramTotal: commandHistogram.totalCount, maxBits: 10, depth: d, bits: b, &storage)
            }
            let simpleSize = BrotliEncoderConstants.maxSimpleDistanceAlphabetSize
            let (distanceDepth, distanceBits) = buildCode(distances.data, depthCount: simpleSize) { h, d, b in
                Codes.buildAndStoreHuffmanTreeFast(
                    h, histogramTotal: distances.totalCount, maxBits: distanceAlphabetBits, depth: d, bits: b,
                    &storage)
            }
            storeDataWithHuffmanCodes(
                input: input, startPosition: startPosition, mask: mask, commands: commands,
                literalDepth: literalDepth, literalBits: literalBits, commandDepth: commandDepth,
                commandBits: commandBits, distanceDepth: distanceDepth, distanceBits: distanceBits, &storage)
        }
        if isLast { storage.jumpToByteBoundary() }
    }

    /// Stores `length` bytes as an uncompressed meta-block (`BrotliStoreUncompressedMetaBlock`).
    static func storeUncompressedMetaBlock(
        isFinal: Bool, input: UnsafePointer<UInt8>, position: Int, mask: Int, length initialLength: Int,
        _ storage: inout Storage
    ) {
        var maskedPosition = position & mask
        var length = initialLength
        Codes.storeUncompressedMetaBlockHeader(length: length, &storage)
        storage.jumpToByteBoundary()
        if maskedPosition + length > mask + 1 {
            let firstLength = mask + 1 - maskedPosition
            storage.appendBytes(input + maskedPosition, count: firstLength)
            length -= firstLength
            maskedPosition = 0
        }
        storage.appendBytes(input + maskedPosition, count: length)
        storage.prepareStorage()
        if isFinal {
            storage.write(1, 1)
            storage.write(1, 1)
            storage.jumpToByteBoundary()
        }
    }
}
