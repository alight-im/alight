/// An encoder that writes what brotli 1.0.9, the version the platform uses, writes for qualities 0-9 in the
/// generic mode without large windows: `BrotliEncoderCompressStream` driving the fast fragment
/// compressors (qualities 0 and 1) or the ring buffer, hasher and meta-block writers (2-9).
final class BrotliStreamEncoder {
    enum Operation {
        case process
        case finish
    }

    private enum StreamState {
        case processing
        case finished
    }

    private static let maxNumDelayedSymbols = 0x2FFF

    let quality: Int
    let lgwin: Int
    let lgblock: Int
    private(set) var sizeHint: Int
    private let distance: BrotliDistanceParameters

    private var inputPosition = 0
    private let ringBuffer: BrotliEncoderRingBuffer
    private var commands: [BrotliCommand] = []
    private var numLiterals = 0
    private var lastInsertLength = 0
    private var lastFlushPosition = 0
    private var lastProcessedPosition = 0
    private var distanceCache = [Int](repeating: 0, count: BrotliEncoderConstants.distanceShortCodes)
    private var savedDistanceCache = [4, 11, 15, 16]
    private var lastBytes: UInt16
    private var lastBytesBits: Int
    private var previousByte: UInt8 = 0
    private var secondPreviousByte: UInt8 = 0
    private var hasher: (any BrotliHasher)?
    private var hasherPrepared = false
    private var onePass = BrotliOnePassFragmentCompressor()
    private var pendingOutput: [UInt8] = []
    private var pendingOffset = 0
    private var streamState = StreamState.processing
    private var isLastBlockEmitted = false
    private(set) var totalOut = 0

    /// An encoder for `quality` (clamped to 0-11, only 0-9 are implemented) and window `lgwin`.
    init(quality requestedQuality: Int, lgwin requestedWindow: Int = 22, sizeHint: Int = 0) {
        quality = min(11, max(0, requestedQuality))
        lgwin = min(24, max(10, requestedWindow))
        if quality <= 1 {
            lgblock = lgwin
        } else if quality < 4 {
            lgblock = 14
        } else {
            lgblock = quality >= 9 && lgwin > 16 ? min(18, lgwin) : 16
        }
        self.sizeHint = sizeHint
        distance = BrotliDistanceParameters(postfixBits: 0, directCodes: 0)
        ringBuffer = BrotliEncoderRingBuffer(windowBits: 1 + max(lgwin, lgblock), tailBits: lgblock)
        distanceCache[0] = 4
        distanceCache[1] = 11
        distanceCache[2] = 15
        distanceCache[3] = 16
        let headerWindow = quality <= 1 ? max(lgwin, 18) : lgwin
        (lastBytes, lastBytesBits) = Self.windowBits(headerWindow)
    }

    /// The stream header's window-size field (`EncodeWindowBits`).
    private static func windowBits(_ lgwin: Int) -> (UInt16, Int) {
        if lgwin == 16 { return (0, 1) }
        if lgwin == 17 { return (1, 7) }
        if lgwin > 17 { return (UInt16(((lgwin - 17) << 1) | 1), 4) }
        return (UInt16(((lgwin - 8) << 4) | 1), 7)
    }

    var isFinished: Bool { streamState == .finished && !hasMoreOutput }
    var hasMoreOutput: Bool { pendingOffset < pendingOutput.count }

    private var inputBlockSize: Int { 1 << lgblock }
    private var unprocessedInputSize: Int { inputPosition - lastProcessedPosition }
    private var remainingInputBlockSize: Int {
        let delta = unprocessedInputSize
        return delta >= inputBlockSize ? 0 : inputBlockSize - delta
    }

    /// Wraps a 64-bit input position into the 32-bit ring-buffer position space (`WrapPosition`).
    private static func wrapPosition(_ position: Int) -> Int {
        var result = UInt32(truncatingIfNeeded: position)
        let gb = position >> 30
        if gb > 2 {
            result = (result & ((1 << 30) - 1)) | UInt32(((gb - 1) & 1) + 1) << 30
        }
        return Int(result)
    }

    private func pushOutput(_ availableOut: inout Int, _ nextOut: inout UnsafeMutablePointer<UInt8>) -> Bool {
        guard hasMoreOutput, availableOut != 0 else { return false }
        let count = min(pendingOutput.count - pendingOffset, availableOut)
        pendingOutput.withUnsafeBufferPointer { nextOut.update(from: $0.baseAddress! + pendingOffset, count: count) }
        nextOut += count
        availableOut -= count
        pendingOffset += count
        totalOut += count
        return true
    }

    private func setPendingOutput(_ storage: borrowing BrotliEncoderBitStorage) {
        pendingOutput = Array(storage.completedBytes)
        pendingOffset = 0
    }

    // MARK: Streaming

    /// Consumes input and produces output like `BrotliEncoderCompressStream` with
    /// `BROTLI_OPERATION_PROCESS` or `BROTLI_OPERATION_FINISH`. Returns false on misuse.
    func compressStream(
        _ operation: Operation, availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Bool {
        if streamState != .processing && availableIn != 0 { return false }
        if quality <= 1 {
            return compressStreamFast(
                operation, availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
        }
        while true {
            let remaining = remainingInputBlockSize
            if remaining != 0 && availableIn != 0 {
                let copySize = min(remaining, availableIn)
                ringBuffer.write(nextIn, count: copySize)
                inputPosition += copySize
                ringBuffer.clearSlackAfterData()
                nextIn += copySize
                availableIn -= copySize
                continue
            }
            if pushOutput(&availableOut, &nextOut) { continue }
            if !hasMoreOutput && streamState == .processing {
                if remaining == 0 || operation != .process {
                    let isLast = availableIn == 0 && operation == .finish
                    updateSizeHint(availableIn)
                    guard encodeData(isLast: isLast) else { return false }
                    if isLast { streamState = .finished }
                    continue
                }
            }
            break
        }
        return true
    }

    private func updateSizeHint(_ availableIn: Int) {
        guard sizeHint == 0 else { return }
        let limit = 1 << 30
        sizeHint = min(unprocessedInputSize + availableIn, limit)
    }

    /// Sizes and clears the fast compressors' hash table (`GetHashTable`).
    private func hashTableSize(_ inputSize: Int) -> Int {
        let maxTableSize = quality == 0 ? 1 << 15 : 1 << 17
        var size = 256
        while size < maxTableSize && size < inputSize { size <<= 1 }
        if quality == 0 && size & 0xAAAAA == 0 { size <<= 1 }
        return size
    }

    /// The direct fragment-compression path of qualities 0 and 1 (`BrotliEncoderCompressStreamFast`).
    private func compressStreamFast(
        _ operation: Operation, availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>
    ) -> Bool {
        let blockSizeLimit = 1 << lgwin
        while true {
            if pushOutput(&availableOut, &nextOut) { continue }
            if !hasMoreOutput && streamState == .processing && (availableIn != 0 || operation != .process) {
                let blockSize = min(blockSizeLimit, availableIn)
                let isLast = availableIn == blockSize && operation == .finish
                var storage = BrotliEncoderBitStorage(capacity: 2 * blockSize + 503)
                storage.position = lastBytesBits
                storage[0] = UInt8(truncatingIfNeeded: lastBytes)
                storage[1] = UInt8(truncatingIfNeeded: lastBytes >> 8)
                let tableSize = hashTableSize(blockSize)
                let table = UnsafeMutablePointer<Int32>.allocate(capacity: tableSize)
                table.initialize(repeating: 0, count: tableSize)
                if quality == 0 {
                    onePass.compress(
                        nextIn, count: blockSize, isLast: isLast, table: table, tableSize: tableSize, &storage)
                } else {
                    BrotliTwoPassFragmentCompressor.compress(
                        nextIn, count: blockSize, isLast: isLast, table: table, tableSize: tableSize, &storage)
                }
                table.deallocate()
                nextIn += blockSize
                availableIn -= blockSize
                setPendingOutput(storage)
                lastBytes = UInt16(storage[storage.position >> 3])
                lastBytesBits = storage.position & 7
                if isLast { streamState = .finished }
                continue
            }
            break
        }
        return true
    }

    // MARK: Meta-block production

    private func makeHasher() -> any BrotliHasher {
        if quality == 4 && sizeHint >= 1 << 20 { return BrotliQuickHasher.make(type: 54) }
        if quality < 5 { return BrotliQuickHasher.make(type: quality) }
        let numLastDistances = quality < 7 ? 4 : (quality < 9 ? 10 : 16)
        if sizeHint >= 1 << 20 && lgwin >= 19 {
            return BrotliChainHasher(
                usesLongHash: true, bucketBits: 15, blockBits: quality - 1, hashLength: 5,
                numLastDistancesToCheck: numLastDistances)
        }
        return BrotliChainHasher(
            usesLongHash: false, bucketBits: quality < 7 ? 14 : 15, blockBits: quality - 1, hashLength: 4,
            numLastDistancesToCheck: numLastDistances)
    }

    /// Extends the pending last command over the start of the new block when it continues the same
    /// copy (`ExtendLastCommand`).
    private func extendLastCommand(bytes: inout Int, wrappedLastProcessedPosition: inout Int) {
        let data = ringBuffer.buffer
        let mask = ringBuffer.mask
        var last = commands[commands.count - 1]
        let maxBackwardDistance = (1 << lgwin) - BrotliEncoderConstants.windowGap
        let lastCopyLength = Int(last.copyLength & 0x1FF_FFFF)
        let lastProcessed = lastProcessedPosition - lastCopyLength
        let maxDistance = min(lastProcessed, maxBackwardDistance)
        let commandDistance = distanceCache[0]
        let code = last.restoreDistanceCode(distance)
        if code < BrotliEncoderConstants.distanceShortCodes
            || code - (BrotliEncoderConstants.distanceShortCodes - 1) == commandDistance
        {
            if commandDistance <= maxDistance {
                while bytes != 0
                    && data[wrappedLastProcessedPosition & mask]
                        == data[(wrappedLastProcessedPosition - commandDistance) & mask]
                {
                    last.copyLength += 1
                    bytes -= 1
                    wrappedLastProcessedPosition += 1
                }
            }
            last.commandPrefix = BrotliCommand.lengthCode(
                insertLength: Int(last.insertLength),
                copyLength: Int(last.copyLength & 0x1FF_FFFF) + Int(last.copyLength >> 25),
                useLastDistance: last.distancePrefix & 0x3FF == 0)
            commands[commands.count - 1] = last
        }
    }

    /// Marks all input processed; true when the wrapped position went backwards.
    private func updateLastProcessedPosition() -> Bool {
        let wrappedLast = Self.wrapPosition(lastProcessedPosition)
        let wrappedInput = Self.wrapPosition(inputPosition)
        lastProcessedPosition = inputPosition
        return wrappedInput < wrappedLast
    }

    /// Processes the buffered input block, emitting a meta-block when due (`EncodeData`).
    private func encodeData(isLast: Bool) -> Bool {
        let delta = unprocessedInputSize
        var bytes = delta
        var wrappedLastProcessedPosition = Self.wrapPosition(lastProcessedPosition)
        let data = ringBuffer.buffer
        let mask = ringBuffer.mask
        if isLastBlockEmitted { return false }
        if isLast { isLastBlockEmitted = true }
        if delta > inputBlockSize { return false }

        // InitOrStitchToPreviousBlock
        let hasher: any BrotliHasher
        if let existing = self.hasher {
            hasher = existing
        } else {
            hasher = makeHasher()
            self.hasher = hasher
            hasherPrepared = false
        }
        if !hasherPrepared {
            let oneShot = wrappedLastProcessedPosition == 0 && isLast
            hasher.prepare(oneShot: oneShot, inputSize: bytes, data: data)
            if wrappedLastProcessedPosition == 0 {
                hasher.dictionary.lookups = 0
                hasher.dictionary.matches = 0
            }
            hasherPrepared = true
        }
        hasher.stitchToPreviousBlock(numBytes: bytes, position: wrappedLastProcessedPosition, data: data, mask: mask)

        if !commands.isEmpty && lastInsertLength == 0 {
            extendLastCommand(bytes: &bytes, wrappedLastProcessedPosition: &wrappedLastProcessedPosition)
        }
        BrotliBackwardReferences.create(
            numBytes: bytes, position: wrappedLastProcessedPosition, ringBuffer: data, mask: mask, quality: quality,
            lgwin: lgwin, distanceParameters: distance, hasher: hasher, distanceCache: &distanceCache,
            lastInsertLength: &lastInsertLength, commands: &commands, numLiterals: &numLiterals)

        let maxLength = 1 << min(1 + max(lgwin, lgblock), 24)
        let maxLiterals = maxLength / 8
        let maxCommands = maxLength / 8
        let processedBytes = inputPosition - lastFlushPosition
        let nextInputFitsMetablock = processedBytes + inputBlockSize <= maxLength
        let shouldFlush = quality < 4 && numLiterals + commands.count >= Self.maxNumDelayedSymbols
        if !isLast && !shouldFlush && nextInputFitsMetablock && numLiterals < maxLiterals
            && commands.count < maxCommands
        {
            if updateLastProcessedPosition() { hasherPrepared = false }
            return true
        }
        if lastInsertLength > 0 {
            commands.append(BrotliCommand(insertOnly: lastInsertLength))
            numLiterals += lastInsertLength
            lastInsertLength = 0
        }
        if !isLast && inputPosition == lastFlushPosition { return true }

        let metablockSize = inputPosition - lastFlushPosition
        var storage = BrotliEncoderBitStorage(capacity: 2 * metablockSize + 503)
        storage.position = lastBytesBits
        storage[0] = UInt8(truncatingIfNeeded: lastBytes)
        storage[1] = UInt8(truncatingIfNeeded: lastBytes >> 8)
        writeMetaBlock(data: data, mask: mask, bytes: metablockSize, isLast: isLast, &storage)
        lastBytes = UInt16(storage[storage.position >> 3])
        lastBytesBits = storage.position & 7
        lastFlushPosition = inputPosition
        if updateLastProcessedPosition() { hasherPrepared = false }
        if lastFlushPosition > 0 { previousByte = data[(lastFlushPosition - 1) & mask] }
        if lastFlushPosition > 1 { secondPreviousByte = data[(lastFlushPosition - 2) & mask] }
        commands.removeAll(keepingCapacity: true)
        numLiterals = 0
        savedDistanceCache = Array(distanceCache.prefix(4))
        setPendingOutput(storage)
        return true
    }

    /// Whether the meta-block is worth compressing: false for near-random literal-only data (`ShouldCompress`).
    private static func shouldCompress(
        _ data: UnsafePointer<UInt8>, mask: Int, lastFlushPosition: Int, bytes: Int, numLiterals: Int, numCommands: Int
    ) -> Bool {
        if bytes <= 2 { return false }
        if numCommands < (bytes >> 8) + 2 && Double(numLiterals) > 0.99 * Double(bytes) {
            var literalHistogram = [UInt32](repeating: 0, count: 256)
            let sampleRate = 13
            let minEntropy = 7.92
            let bitCostThreshold = Double(bytes) * minEntropy / Double(sampleRate)
            let t = (bytes + sampleRate - 1) / sampleRate
            var pos = UInt32(truncatingIfNeeded: lastFlushPosition)
            for _ in 0..<t {
                literalHistogram[Int(data[Int(pos) & mask])] += 1
                pos &+= UInt32(sampleRate)
            }
            if BrotliEntropy.bitsEntropy(literalHistogram, size: 256) > bitCostThreshold { return false }
        }
        return true
    }

    private func restoreDistanceCache() {
        for i in 0..<4 { distanceCache[i] = savedDistanceCache[i] }
    }

    /// Writes the meta-block of the pending commands (`WriteMetaBlockInternal`).
    private func writeMetaBlock(
        data: UnsafePointer<UInt8>, mask: Int, bytes: Int, isLast: Bool, _ storage: inout BrotliEncoderBitStorage
    ) {
        let wrappedLastFlushPosition = Self.wrapPosition(lastFlushPosition)
        if bytes == 0 {
            storage.write(2, 3)
            storage.position = (storage.position + 7) & ~7
            return
        }
        if !Self.shouldCompress(
            data, mask: mask, lastFlushPosition: lastFlushPosition, bytes: bytes, numLiterals: numLiterals,
            numCommands: commands.count)
        {
            restoreDistanceCache()
            BrotliMetaBlockStorage.storeUncompressedMetaBlock(
                isFinal: isLast, input: data, position: wrappedLastFlushPosition, mask: mask, length: bytes, &storage)
            return
        }
        let savedLastBytes = UInt16(storage[1]) << 8 | UInt16(storage[0])
        let savedLastBytesBits = storage.position
        let pending = commands[...]
        if quality <= 2 {
            BrotliMetaBlockStorage.storeMetaBlockFast(
                input: data, startPosition: wrappedLastFlushPosition, length: bytes, mask: mask, isLast: isLast,
                distance: distance, commands: pending, &storage)
        } else if quality < 4 {
            BrotliMetaBlockStorage.storeMetaBlockTrivial(
                input: data, startPosition: wrappedLastFlushPosition, length: bytes, mask: mask, isLast: isLast,
                distance: distance, commands: pending, &storage)
        } else {
            let (numContexts, staticContextMap) = BrotliLiteralContextModeling.decide(
                data, start: wrappedLastFlushPosition, length: bytes, mask: mask, quality: quality, sizeHint: sizeHint)
            var split = BrotliMetaBlockSplit.buildGreedy(
                ringBuffer: data, position: wrappedLastFlushPosition, mask: mask, previousByte: previousByte,
                secondPreviousByte: secondPreviousByte, numContexts: numContexts, staticContextMap: staticContextMap,
                commands: pending)
            split.optimizeHistograms(numDistanceCodes: Int(distance.alphabetSizeLimit))
            BrotliMetaBlockStorage.storeMetaBlock(
                input: data, startPosition: wrappedLastFlushPosition, length: bytes, mask: mask,
                previousByte: previousByte, secondPreviousByte: secondPreviousByte, isLast: isLast,
                distance: distance, commands: pending, split: split, &storage)
        }
        if bytes + 4 < storage.position >> 3 {
            restoreDistanceCache()
            storage[0] = UInt8(truncatingIfNeeded: savedLastBytes)
            storage[1] = UInt8(truncatingIfNeeded: savedLastBytes >> 8)
            storage.position = savedLastBytesBits
            BrotliMetaBlockStorage.storeUncompressedMetaBlock(
                isFinal: isLast, input: data, position: wrappedLastFlushPosition, mask: mask, length: bytes, &storage)
        }
    }
}

extension BrotliStreamEncoder {
    /// The largest stream `BrotliEncoderCompress` may return (`BrotliEncoderMaxCompressedSize`).
    static func maxCompressedSize(_ inputSize: Int) -> Int {
        if inputSize == 0 { return 2 }
        let numLargeBlocks = inputSize >> 14
        return inputSize + 2 + 4 * numLargeBlocks + 3 + 1
    }

    /// Wraps input in uncompressed meta-blocks under a 1 KiB window (`MakeUncompressedStream`).
    static func uncompressedStream(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        if input.isEmpty { return [6] }
        var output: [UInt8] = [0x21, 0x03]
        output.reserveCapacity(maxCompressedSize(input.count))
        var offset = 0
        var size = input.count
        while size > 0 {
            let chunk = min(size, 1 << 24)
            var nibbles: UInt32 = 0
            if chunk > 1 << 16 { nibbles = chunk > 1 << 20 ? 2 : 1 }
            let bits = (nibbles << 1) | (UInt32(chunk - 1) << 3) | (1 << (19 + 4 * nibbles))
            output.append(UInt8(truncatingIfNeeded: bits))
            output.append(UInt8(truncatingIfNeeded: bits >> 8))
            output.append(UInt8(truncatingIfNeeded: bits >> 16))
            if nibbles == 2 { output.append(UInt8(truncatingIfNeeded: bits >> 24)) }
            output.append(contentsOf: input[offset..<(offset + chunk)])
            offset += chunk
            size -= chunk
        }
        output.append(3)
        return output
    }

    /// The complete stream `BrotliEncoderCompress(quality, 22, BROTLI_MODE_GENERIC, ...)` produces
    /// with unlimited output space.
    static func compressedStream(_ input: UnsafeBufferPointer<UInt8>, quality: Int) -> [UInt8] {
        guard let base = input.baseAddress, !input.isEmpty else { return [6] }
        let encoder = BrotliStreamEncoder(quality: quality, lgwin: 22, sizeHint: input.count)
        var output: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        var availableIn = input.count
        var nextIn = base
        chunk.withUnsafeMutableBufferPointer { chunk in
            repeat {
                var availableOut = chunk.count
                var nextOut = chunk.baseAddress!
                _ = encoder.compressStream(
                    .finish, availableIn: &availableIn, nextIn: &nextIn, availableOut: &availableOut, nextOut: &nextOut)
                output.append(contentsOf: chunk.prefix(chunk.count - availableOut))
            } while !encoder.isFinished
        }
        return output
    }

    /// `BrotliEncoderCompress` into `capacity` bytes: the compressed stream when it fits and is no
    /// larger than `maxCompressedSize`, else the uncompressed stream when that fits, else nil.
    static func compress(_ input: UnsafeBufferPointer<UInt8>, quality: Int, capacity: Int) -> [UInt8]? {
        guard capacity > 0 else { return nil }
        if input.isEmpty { return [6] }
        let maxOut = maxCompressedSize(input.count)
        let compressed = compressedStream(input, quality: quality)
        if compressed.count <= capacity && compressed.count <= maxOut { return compressed }
        if capacity >= maxOut { return uncompressedStream(input) }
        return nil
    }
}
