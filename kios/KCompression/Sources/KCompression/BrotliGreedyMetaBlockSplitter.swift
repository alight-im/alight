import Foundation

/// A symbol histogram of the brotli encoder (`HistogramLiteral`, `HistogramCommand`, `HistogramDistance`).
struct BrotliHistogram {
    var data: [UInt32]
    var totalCount = 0

    init(size: Int) {
        data = [UInt32](repeating: 0, count: size)
    }

    mutating func clear() {
        for i in data.indices { data[i] = 0 }
        totalCount = 0
    }

    @inline(__always)
    mutating func add(_ symbol: Int) {
        data[symbol] += 1
        totalCount += 1
    }

    mutating func add(_ other: BrotliHistogram) {
        totalCount += other.totalCount
        for i in data.indices { data[i] &+= other.data[i] }
    }
}

/// Block types and lengths of one symbol category (`BlockSplit`).
struct BrotliBlockSplit {
    var numTypes = 0
    var numBlocks = 0
    var types: [UInt8] = []
    var lengths: [UInt32] = []
}

/// The block splits, context maps and histograms of a meta-block (`MetaBlockSplit`).
struct BrotliMetaBlockSplit {
    var literalSplit = BrotliBlockSplit()
    var commandSplit = BrotliBlockSplit()
    var distanceSplit = BrotliBlockSplit()
    var literalContextMap: [UInt32] = []
    var distanceContextMap: [UInt32] = []
    var literalHistograms: [BrotliHistogram] = []
    var commandHistograms: [BrotliHistogram] = []
    var distanceHistograms: [BrotliHistogram] = []
}

/// Entropy estimates of the brotli encoder (`bit_cost.h`, `fast_log.h`).
enum BrotliEntropy {
    @inline(__always)
    static func fastLog2(_ v: Int) -> Double {
        v < 256 ? BrotliEncoderTables.log2Table[v] : log2(Double(v))
    }

    /// Shannon entropy of `size` counts in bits, and their sum (`ShannonEntropy`).
    static func shannonEntropy(_ population: UnsafePointer<UInt32>, size: Int) -> (entropy: Double, total: Int) {
        var sum = 0
        var result = 0.0
        for i in 0..<size {
            let p = Int(population[i])
            sum += p
            result -= Double(p) * fastLog2(p)
        }
        if sum != 0 { result += Double(sum) * fastLog2(sum) }
        return (result, sum)
    }

    /// Shannon entropy, at least one bit per symbol (`BitsEntropy`).
    static func bitsEntropy(_ population: UnsafePointer<UInt32>, size: Int) -> Double {
        let (entropy, sum) = shannonEntropy(population, size: size)
        return entropy < Double(sum) ? Double(sum) : entropy
    }

    static func bitsEntropy(_ population: [UInt32], size: Int) -> Double {
        population.withUnsafeBufferPointer { bitsEntropy($0.baseAddress!, size: size) }
    }

    static func shannonEntropy(_ population: [UInt32], offset: Int = 0, size: Int) -> Double {
        population.withUnsafeBufferPointer { shannonEntropy($0.baseAddress! + offset, size: size).entropy }
    }
}

/// Greedy block splitting of qualities 4-9 (brotli 1.0.9 `metablock.c`, `metablock_inc.h`):
/// blocks grow symbol by symbol and are split, merged with the previous block, or merged with the
/// block before it by comparing entropies.
struct BrotliGreedyBlockSplitter {
    let alphabetSize: Int
    let minBlockSize: Int
    let splitThreshold: Double
    var numBlocks = 0
    var split: BrotliBlockSplit
    var histograms: [BrotliHistogram]
    var histogramsSize: Int
    var targetBlockSize: Int
    var blockSize = 0
    var currentHistogramIndex = 0
    var lastHistogramIndex = [0, 0]
    var lastEntropy = [0.0, 0.0]
    var mergeLastCount = 0

    init(alphabetSize: Int, histogramSize: Int, minBlockSize: Int, splitThreshold: Double, numSymbols: Int) {
        let maxNumBlocks = numSymbols / minBlockSize + 1
        let maxNumTypes = min(maxNumBlocks, BrotliEncoderConstants.maxNumberOfBlockTypes + 1)
        self.alphabetSize = alphabetSize
        self.minBlockSize = minBlockSize
        self.splitThreshold = splitThreshold
        split = BrotliBlockSplit()
        split.types = [UInt8](repeating: 0, count: maxNumBlocks)
        split.lengths = [UInt32](repeating: 0, count: maxNumBlocks)
        split.numBlocks = maxNumBlocks
        histogramsSize = maxNumTypes
        histograms = [BrotliHistogram](repeating: BrotliHistogram(size: histogramSize), count: maxNumTypes)
        targetBlockSize = minBlockSize
    }

    mutating func finishBlock(isFinal: Bool) {
        blockSize = max(blockSize, minBlockSize)
        if numBlocks == 0 {
            split.lengths[0] = UInt32(blockSize)
            split.types[0] = 0
            lastEntropy[0] = BrotliEntropy.bitsEntropy(histograms[0].data, size: alphabetSize)
            lastEntropy[1] = lastEntropy[0]
            numBlocks += 1
            split.numTypes += 1
            currentHistogramIndex += 1
            if currentHistogramIndex < histogramsSize { histograms[currentHistogramIndex].clear() }
            blockSize = 0
        } else if blockSize > 0 {
            let entropy = BrotliEntropy.bitsEntropy(histograms[currentHistogramIndex].data, size: alphabetSize)
            var combined = [histograms[currentHistogramIndex], histograms[currentHistogramIndex]]
            var combinedEntropy = [0.0, 0.0]
            var diff = [0.0, 0.0]
            for j in 0..<2 {
                combined[j].add(histograms[lastHistogramIndex[j]])
                combinedEntropy[j] = BrotliEntropy.bitsEntropy(combined[j].data, size: alphabetSize)
                diff[j] = combinedEntropy[j] - entropy - lastEntropy[j]
            }
            if split.numTypes < BrotliEncoderConstants.maxNumberOfBlockTypes && diff[0] > splitThreshold
                && diff[1] > splitThreshold
            {
                split.lengths[numBlocks] = UInt32(blockSize)
                split.types[numBlocks] = UInt8(truncatingIfNeeded: split.numTypes)
                lastHistogramIndex[1] = lastHistogramIndex[0]
                lastHistogramIndex[0] = Int(UInt8(truncatingIfNeeded: split.numTypes))
                lastEntropy[1] = lastEntropy[0]
                lastEntropy[0] = entropy
                numBlocks += 1
                split.numTypes += 1
                currentHistogramIndex += 1
                if currentHistogramIndex < histogramsSize { histograms[currentHistogramIndex].clear() }
                blockSize = 0
                mergeLastCount = 0
                targetBlockSize = minBlockSize
            } else if diff[1] < diff[0] - 20.0 {
                split.lengths[numBlocks] = UInt32(blockSize)
                split.types[numBlocks] = split.types[numBlocks - 2]
                lastHistogramIndex.swapAt(0, 1)
                histograms[lastHistogramIndex[0]] = combined[1]
                lastEntropy[1] = lastEntropy[0]
                lastEntropy[0] = combinedEntropy[1]
                numBlocks += 1
                blockSize = 0
                histograms[currentHistogramIndex].clear()
                mergeLastCount = 0
                targetBlockSize = minBlockSize
            } else {
                split.lengths[numBlocks - 1] += UInt32(blockSize)
                histograms[lastHistogramIndex[0]] = combined[0]
                lastEntropy[0] = combinedEntropy[0]
                if split.numTypes == 1 { lastEntropy[1] = lastEntropy[0] }
                blockSize = 0
                histograms[currentHistogramIndex].clear()
                mergeLastCount += 1
                if mergeLastCount > 1 { targetBlockSize += minBlockSize }
            }
        }
        if isFinal {
            histogramsSize = split.numTypes
            split.numBlocks = numBlocks
        }
    }

    @inline(__always)
    mutating func addSymbol(_ symbol: Int) {
        histograms[currentHistogramIndex].add(symbol)
        blockSize += 1
        if blockSize == targetBlockSize { finishBlock(isFinal: false) }
    }

    /// The finished split and its histograms.
    func result() -> (BrotliBlockSplit, [BrotliHistogram]) {
        (split, Array(histograms.prefix(histogramsSize)))
    }
}

/// Greedy literal block splitting under a static context map (`ContextBlockSplitter`).
struct BrotliContextBlockSplitter {
    static let maxStaticContexts = 13

    let alphabetSize: Int
    let numContexts: Int
    let maxBlockTypes: Int
    let minBlockSize: Int
    let splitThreshold: Double
    var numBlocks = 0
    var split: BrotliBlockSplit
    var histograms: [BrotliHistogram]
    var histogramsSize: Int
    var targetBlockSize: Int
    var blockSize = 0
    var currentHistogramIndex = 0
    var lastHistogramIndex = [0, 0]
    var lastEntropy = [Double](repeating: 0, count: 2 * maxStaticContexts)
    var mergeLastCount = 0

    init(alphabetSize: Int, numContexts: Int, minBlockSize: Int, splitThreshold: Double, numSymbols: Int) {
        let maxNumBlocks = numSymbols / minBlockSize + 1
        self.alphabetSize = alphabetSize
        self.numContexts = numContexts
        maxBlockTypes = BrotliEncoderConstants.maxNumberOfBlockTypes / numContexts
        self.minBlockSize = minBlockSize
        self.splitThreshold = splitThreshold
        let maxNumTypes = min(maxNumBlocks, maxBlockTypes + 1)
        split = BrotliBlockSplit()
        split.types = [UInt8](repeating: 0, count: maxNumBlocks)
        split.lengths = [UInt32](repeating: 0, count: maxNumBlocks)
        split.numBlocks = maxNumBlocks
        histogramsSize = maxNumTypes * numContexts
        histograms = [BrotliHistogram](repeating: BrotliHistogram(size: alphabetSize), count: histogramsSize)
        targetBlockSize = minBlockSize
    }

    private mutating func clearHistograms(from index: Int) {
        for i in 0..<numContexts { histograms[index + i].clear() }
    }

    mutating func finishBlock(isFinal: Bool) {
        if blockSize < minBlockSize { blockSize = minBlockSize }
        if numBlocks == 0 {
            split.lengths[0] = UInt32(blockSize)
            split.types[0] = 0
            for i in 0..<numContexts {
                lastEntropy[i] = BrotliEntropy.bitsEntropy(histograms[i].data, size: alphabetSize)
                lastEntropy[numContexts + i] = lastEntropy[i]
            }
            numBlocks += 1
            split.numTypes += 1
            currentHistogramIndex += numContexts
            if currentHistogramIndex < histogramsSize { clearHistograms(from: currentHistogramIndex) }
            blockSize = 0
        } else if blockSize > 0 {
            var entropy = [Double](repeating: 0, count: Self.maxStaticContexts)
            var combined = [BrotliHistogram](repeating: BrotliHistogram(size: alphabetSize), count: 2 * numContexts)
            var combinedEntropy = [Double](repeating: 0, count: 2 * Self.maxStaticContexts)
            var diff = [0.0, 0.0]
            for i in 0..<numContexts {
                let currentIndex = currentHistogramIndex + i
                entropy[i] = BrotliEntropy.bitsEntropy(histograms[currentIndex].data, size: alphabetSize)
                for j in 0..<2 {
                    let jx = j * numContexts + i
                    combined[jx] = histograms[currentIndex]
                    combined[jx].add(histograms[lastHistogramIndex[j] + i])
                    combinedEntropy[jx] = BrotliEntropy.bitsEntropy(combined[jx].data, size: alphabetSize)
                    diff[j] += combinedEntropy[jx] - entropy[i] - lastEntropy[jx]
                }
            }
            if split.numTypes < maxBlockTypes && diff[0] > splitThreshold && diff[1] > splitThreshold {
                split.lengths[numBlocks] = UInt32(blockSize)
                split.types[numBlocks] = UInt8(truncatingIfNeeded: split.numTypes)
                lastHistogramIndex[1] = lastHistogramIndex[0]
                lastHistogramIndex[0] = split.numTypes * numContexts
                for i in 0..<numContexts {
                    lastEntropy[numContexts + i] = lastEntropy[i]
                    lastEntropy[i] = entropy[i]
                }
                numBlocks += 1
                split.numTypes += 1
                currentHistogramIndex += numContexts
                if currentHistogramIndex < histogramsSize { clearHistograms(from: currentHistogramIndex) }
                blockSize = 0
                mergeLastCount = 0
                targetBlockSize = minBlockSize
            } else if diff[1] < diff[0] - 20.0 {
                split.lengths[numBlocks] = UInt32(blockSize)
                split.types[numBlocks] = split.types[numBlocks - 2]
                lastHistogramIndex.swapAt(0, 1)
                for i in 0..<numContexts {
                    histograms[lastHistogramIndex[0] + i] = combined[numContexts + i]
                    lastEntropy[numContexts + i] = lastEntropy[i]
                    lastEntropy[i] = combinedEntropy[numContexts + i]
                    histograms[currentHistogramIndex + i].clear()
                }
                numBlocks += 1
                blockSize = 0
                mergeLastCount = 0
                targetBlockSize = minBlockSize
            } else {
                split.lengths[numBlocks - 1] += UInt32(blockSize)
                for i in 0..<numContexts {
                    histograms[lastHistogramIndex[0] + i] = combined[i]
                    lastEntropy[i] = combinedEntropy[i]
                    if split.numTypes == 1 { lastEntropy[numContexts + i] = lastEntropy[i] }
                    histograms[currentHistogramIndex + i].clear()
                }
                blockSize = 0
                mergeLastCount += 1
                if mergeLastCount > 1 { targetBlockSize += minBlockSize }
            }
        }
        if isFinal {
            histogramsSize = split.numTypes * numContexts
            split.numBlocks = numBlocks
        }
    }

    @inline(__always)
    mutating func addSymbol(_ symbol: Int, context: Int) {
        histograms[currentHistogramIndex + context].add(symbol)
        blockSize += 1
        if blockSize == targetBlockSize { finishBlock(isFinal: false) }
    }

    func result() -> (BrotliBlockSplit, [BrotliHistogram]) {
        (split, Array(histograms.prefix(histogramsSize)))
    }
}

extension BrotliMetaBlockSplit {
    /// Builds the meta-block split greedily (`BrotliBuildMetaBlockGreedy`).
    static func buildGreedy(
        ringBuffer: UnsafePointer<UInt8>, position startPosition: Int, mask: Int, previousByte: UInt8,
        secondPreviousByte: UInt8, numContexts: Int, staticContextMap: [UInt32]?, commands: ArraySlice<BrotliCommand>
    ) -> BrotliMetaBlockSplit {
        var pos = startPosition
        var prevByte = previousByte
        var prevByte2 = secondPreviousByte
        var numLiterals = 0
        for command in commands { numLiterals += Int(command.insertLength) }
        var plainLiterals: BrotliGreedyBlockSplitter?
        var contextLiterals: BrotliContextBlockSplitter?
        if numContexts == 1 {
            plainLiterals = BrotliGreedyBlockSplitter(
                alphabetSize: 256, histogramSize: 256, minBlockSize: 512, splitThreshold: 400.0, numSymbols: numLiterals)
        } else {
            contextLiterals = BrotliContextBlockSplitter(
                alphabetSize: 256, numContexts: numContexts, minBlockSize: 512, splitThreshold: 400.0,
                numSymbols: numLiterals)
        }
        var commandBlocks = BrotliGreedyBlockSplitter(
            alphabetSize: BrotliEncoderConstants.numCommandSymbols, histogramSize: BrotliEncoderConstants.numCommandSymbols,
            minBlockSize: 1024, splitThreshold: 500.0, numSymbols: commands.count)
        var distanceBlocks = BrotliGreedyBlockSplitter(
            alphabetSize: 64, histogramSize: BrotliEncoderConstants.numHistogramDistanceSymbols, minBlockSize: 512,
            splitThreshold: 100.0, numSymbols: commands.count)
        let lut = BrotliEncoderTables.utf8ContextLookup
        for command in commands {
            commandBlocks.addSymbol(Int(command.commandPrefix))
            for _ in 0..<Int(command.insertLength) {
                let literal = ringBuffer[pos & mask]
                if numContexts == 1 {
                    plainLiterals!.addSymbol(Int(literal))
                } else {
                    let context = Int(lut[Int(prevByte)] | lut[256 + Int(prevByte2)])
                    contextLiterals!.addSymbol(Int(literal), context: Int(staticContextMap![context]))
                }
                prevByte2 = prevByte
                prevByte = literal
                pos += 1
            }
            pos += command.copyLengthValue
            if command.copyLengthValue != 0 {
                prevByte2 = ringBuffer[(pos - 2) & mask]
                prevByte = ringBuffer[(pos - 1) & mask]
                if command.commandPrefix >= 128 {
                    distanceBlocks.addSymbol(Int(command.distancePrefix & 0x3FF))
                }
            }
        }
        var split = BrotliMetaBlockSplit()
        if numContexts == 1 {
            plainLiterals!.finishBlock(isFinal: true)
            (split.literalSplit, split.literalHistograms) = plainLiterals!.result()
        } else {
            contextLiterals!.finishBlock(isFinal: true)
            (split.literalSplit, split.literalHistograms) = contextLiterals!.result()
        }
        commandBlocks.finishBlock(isFinal: true)
        (split.commandSplit, split.commandHistograms) = commandBlocks.result()
        distanceBlocks.finishBlock(isFinal: true)
        (split.distanceSplit, split.distanceHistograms) = distanceBlocks.result()
        if numContexts > 1, let staticContextMap {
            let numTypes = split.literalSplit.numTypes
            split.literalContextMap = [UInt32](repeating: 0, count: numTypes << BrotliEncoderConstants.literalContextBits)
            for i in 0..<numTypes {
                let offset = UInt32(i * numContexts)
                for j in 0..<(1 << BrotliEncoderConstants.literalContextBits) {
                    split.literalContextMap[(i << BrotliEncoderConstants.literalContextBits) + j] =
                        offset + staticContextMap[j]
                }
            }
        }
        return split
    }

    /// Smooths every histogram for run-length coding (`BrotliOptimizeHistograms`).
    mutating func optimizeHistograms(numDistanceCodes: Int) {
        for i in literalHistograms.indices {
            literalHistograms[i].data.withUnsafeMutableBufferPointer {
                BrotliHuffmanCodeConstruction.optimizeCountsForRle(256, $0.baseAddress!)
            }
        }
        for i in commandHistograms.indices {
            commandHistograms[i].data.withUnsafeMutableBufferPointer {
                BrotliHuffmanCodeConstruction.optimizeCountsForRle(
                    BrotliEncoderConstants.numCommandSymbols, $0.baseAddress!)
            }
        }
        for i in distanceHistograms.indices {
            distanceHistograms[i].data.withUnsafeMutableBufferPointer {
                BrotliHuffmanCodeConstruction.optimizeCountsForRle(numDistanceCodes, $0.baseAddress!)
            }
        }
    }
}
