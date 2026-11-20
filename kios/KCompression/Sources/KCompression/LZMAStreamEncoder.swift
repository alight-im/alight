/// The platform's LZMA (0x306) stream encoder, call for call.
///
/// `compression_stream_init(ENCODE, COMPRESSION_LZMA)` opens liblzma 5.4.3
/// with `lzma_easy_encoder(strm, 6, LZMA_CHECK_NONE)`, and every
/// `compression_stream_process` runs one `lzma_code` call: `LZMA_FINISH` once
/// any call has carried `COMPRESSION_STREAM_FINALIZE` (the flag is sticky),
/// `LZMA_RUN` before. `LZMA_OK` and `LZMA_BUF_ERROR` report OK,
/// `LZMA_STREAM_END` reports END and anything else ERROR.
///
/// This type is a resumable port of that encoder chain, so it consumes and
/// produces exactly what the platform does on every call:
///
/// - `lzma_code`: after the first finishing call, a call whose input size
///   differs from what the previous call left is an error that moves
///   nothing; once the stream has ended every call reports END.
/// - Stream: the 12-byte stream header, then (only on a call that brings
///   input) the 12-byte block header, the block, and once finishing has
///   drained all input, block padding, index and footer. Each stage copies
///   as much as the output buffer takes.
/// - LZ window: input is copied into a 12.5 MiB window (8 MiB dictionary
///   plus reserves) only when the encoder has caught up with the read limit,
///   which trails the written data by 4370 bytes until finishing.
/// - LZMA2: a chunk is encoded into a private buffer and copied out only when
///   it is complete (2 MiB of input, or 65536 - 4097 bytes of output with the
///   range coder's pending bytes); a chunk that did not shrink is stored.
/// - LZMA: the normal-mode optimal parser over a binary-tree match finder
///   (bt4, depth 48, nice length 64), with the range coder's symbol queue.
///
/// The dispatcher rule that an OK call moving neither pointer while
/// finalizing reports ERROR belongs to the caller.
final class LZMAStreamEncoder {
    enum Result { case ok, end, error }

    /// `lzma_code`'s internal sequence.
    private enum CallSequence { case run, finish, end, error }

    /// The stream encoder's sequence; header, block header and trailer are
    /// byte copies out of `pendingBytes`.
    private enum StreamStage { case streamHeader, blockInit, blockHeader, blockEncode, trailer }

    private var callSequence = CallSequence.run
    private var finalizeRequested = false
    private var lastAvailableIn = 0
    private var stage = StreamStage.streamHeader
    private var pendingBytes: [UInt8]
    private var pendingPosition = 0
    private var blockCompressedSize = 0
    private var blockUncompressedSize = 0
    private let coder = LZMA2WindowCoder()

    private static let blockHeader: [UInt8] = {
        // Size byte, flags (one filter, no sizes), LZMA2 filter id 0x21, one
        // property byte: dictionary 8 MiB (0x16), padding, CRC-32.
        var header: [UInt8] = [0x02, 0x00, 0x21, 0x01, 0x16, 0x00, 0x00, 0x00]
        header += littleEndian32(LZMAStreamCRC32.checksum(header[...]))
        return header
    }()

    init() {
        let flags: [UInt8] = [0x00, 0x00]
        pendingBytes = [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00] + flags + Self.littleEndian32(LZMAStreamCRC32.checksum(flags[...]))
    }

    /// Runs one `compression_stream_process` call.
    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>,
        finalize: Bool
    ) -> Result {
        finalizeRequested = finalizeRequested || finalize
        let finishing = finalizeRequested
        switch callSequence {
        case .run:
            if finishing { callSequence = .finish }
        case .finish:
            if availableIn != lastAvailableIn { return .error }
        case .end:
            return .end
        case .error:
            return .error
        }
        guard availableIn >= 0, availableOut >= 0 else { return .error }
        var inPosition = 0
        var outPosition = 0
        let ended = encodeStream(
            input: nextIn, inPosition: &inPosition, inSize: availableIn,
            output: nextOut, outPosition: &outPosition, outSize: availableOut, finishing: finishing)
        nextIn += inPosition
        availableIn -= inPosition
        nextOut += outPosition
        availableOut -= outPosition
        lastAvailableIn = availableIn
        guard ended else { return .ok }
        callSequence = .end
        return .end
    }

    /// `stream_encode`; returns true at the end of the stream.
    private func encodeStream(
        input: UnsafePointer<UInt8>, inPosition: inout Int, inSize: Int,
        output: UnsafeMutablePointer<UInt8>, outPosition: inout Int, outSize: Int, finishing: Bool
    ) -> Bool {
        while outPosition < outSize {
            switch stage {
            case .streamHeader, .blockHeader, .trailer:
                let count = min(pendingBytes.count - pendingPosition, outSize - outPosition)
                for index in 0..<count { output[outPosition + index] = pendingBytes[pendingPosition + index] }
                pendingPosition += count
                outPosition += count
                if pendingPosition < pendingBytes.count { return false }
                if stage == .trailer { return true }
                pendingPosition = 0
                stage = stage == .streamHeader ? .blockInit : .blockEncode
            case .blockInit:
                if inPosition == inSize {
                    if !finishing { return false }
                    pendingBytes = Self.trailer(block: nil)
                    stage = .trailer
                } else {
                    pendingBytes = Self.blockHeader
                    stage = .blockHeader
                }
            case .blockEncode:
                let inStart = inPosition
                let outStart = outPosition
                let ended = coder.encode(
                    input: input, inPosition: &inPosition, inSize: inSize,
                    output: output, outPosition: &outPosition, outSize: outSize, finishing: finishing)
                blockCompressedSize += outPosition - outStart
                blockUncompressedSize += inPosition - inStart
                if !ended { return false }
                pendingBytes = Self.trailer(block: (blockCompressedSize, blockUncompressedSize))
                pendingPosition = 0
                stage = .trailer
            }
        }
        return false
    }

    /// Block padding (when a block was written), index and stream footer.
    private static func trailer(block: (compressed: Int, uncompressed: Int)?) -> [UInt8] {
        var bytes = [UInt8]()
        var index: [UInt8] = [0x00]
        if let block {
            bytes += [UInt8](repeating: 0, count: (4 - block.compressed & 3) & 3)
            index += variableLength(1)
            index += variableLength(blockHeader.count + block.compressed)
            index += variableLength(block.uncompressed)
        } else {
            index += variableLength(0)
        }
        index += [UInt8](repeating: 0, count: (4 - index.count & 3) & 3)
        index += littleEndian32(LZMAStreamCRC32.checksum(index[...]))
        bytes += index
        var footer = littleEndian32(UInt32(index.count / 4 - 1)) + [0x00, 0x00]
        footer = littleEndian32(LZMAStreamCRC32.checksum(footer[...])) + footer + [0x59, 0x5a]
        return bytes + footer
    }

    private static func variableLength(_ value: Int) -> [UInt8] {
        var value = value
        var bytes = [UInt8]()
        while value >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    private static func littleEndian32(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}

// MARK: - CRC-32

/// The reflected CRC-32 (polynomial 0xEDB88320) used by the xz container and
/// by the match finder's hashes.
private enum LZMAStreamCRC32 {
    static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? (value >> 1) ^ 0xedb8_8320 : value >> 1 }
        return value
    }

    static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes { crc = table[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] ^ (crc >> 8) }
        return ~crc
    }
}

// MARK: - LZ window and match finder

/// liblzma's `lzma_mf` with the bt4 match finder at preset 6. Positions in
/// the hash heads and tree are `readPosition + offset`, so 0 means empty;
/// `offset` grows as the window moves and the tables are normalized before
/// a position would reach 2^32 - 1.
private final class LZMAStreamMatchFinder {
    static let dictionarySize = 1 << 23
    static let niceLength = 64
    static let depth = 48
    static let matchLengthMax = 273
    static let optimumCount = 1 << 12
    static let loopInputMax = optimumCount + 1
    private static let compareSlack = 16
    private static let hash2Size = 1 << 10
    private static let hash3Size = 1 << 16
    private static let hash3Base = hash2Size
    private static let hash4Base = hash2Size + hash3Size

    let size: Int
    let keepSizeBefore: Int
    let keepSizeAfter: Int
    let buffer: UnsafeMutablePointer<UInt8>
    var offset: Int
    var readPosition = 0
    var readAhead = 0
    var readLimit = 0
    var writePosition = 0
    var pending = 0
    /// `mf->action != LZMA_RUN`: the last input has been copied in.
    var isFinishing = false
    private let hash: UnsafeMutablePointer<UInt32>
    private let hashCount: Int
    private let son: UnsafeMutablePointer<UInt32>
    private let sonCount: Int
    private var cyclicPosition = 0
    private let cyclicSize: Int
    private let hashMask: UInt32
    private let crc: UnsafeMutablePointer<UInt32>
    /// Matches of the last search, shortest first: lengths and distances - 1.
    let matchLengths: UnsafeMutablePointer<Int>
    let matchDistances: UnsafeMutablePointer<Int>

    init() {
        let dictionary = Self.dictionarySize
        let beforeSize = Self.optimumCount
        let afterSize = Self.loopInputMax
        keepSizeBefore = beforeSize + dictionary
        keepSizeAfter = afterSize + Self.matchLengthMax
        let reserve = dictionary / 2 + (beforeSize + Self.matchLengthMax + afterSize) / 2 + (1 << 19)
        size = keepSizeBefore + reserve + keepSizeAfter
        cyclicSize = dictionary + 1
        offset = cyclicSize
        var mask = UInt32(dictionary - 1)
        mask |= mask >> 1
        mask |= mask >> 2
        mask |= mask >> 4
        mask |= mask >> 8
        mask >>= 1
        mask |= 0xffff
        if mask > 1 << 24 { mask >>= 1 }
        hashMask = mask
        hashCount = Int(mask) + 1 + Self.hash2Size + Self.hash3Size
        sonCount = 2 * cyclicSize
        buffer = .allocate(capacity: size + Self.compareSlack)
        buffer.initialize(repeating: 0, count: size + Self.compareSlack)
        hash = .allocate(capacity: hashCount)
        hash.initialize(repeating: 0, count: hashCount)
        son = .allocate(capacity: sonCount)
        son.initialize(repeating: 0, count: sonCount)
        crc = .allocate(capacity: 256)
        crc.initialize(from: LZMAStreamCRC32.table, count: 256)
        matchLengths = .allocate(capacity: Self.matchLengthMax + 1)
        matchLengths.initialize(repeating: 0, count: Self.matchLengthMax + 1)
        matchDistances = .allocate(capacity: Self.matchLengthMax + 1)
        matchDistances.initialize(repeating: 0, count: Self.matchLengthMax + 1)
    }

    deinit {
        buffer.deallocate()
        hash.deallocate()
        son.deallocate()
        crc.deallocate()
        matchLengths.deallocate()
        matchDistances.deallocate()
    }

    var available: Int { writePosition - readPosition }
    var unencoded: Int { writePosition - readPosition + readAhead }

    /// `lzma_memcmplen`: the length of the common run of the bytes at the
    /// two buffer offsets, starting from `length`, at most `limit`.
    @inline(__always)
    func matchLength(_ first: Int, _ second: Int, from length: Int, limit: Int) -> Int {
        var length = length
        while length < limit && buffer[first + length] == buffer[second + length] { length += 1 }
        return length
    }

    // MARK: Window

    /// `fill_window`: copies input into the window once the encoder has
    /// caught up with the read limit.
    func fill(input: UnsafePointer<UInt8>, inPosition: inout Int, inSize: Int, finishing: Bool) {
        if readPosition >= size - keepSizeAfter { moveWindow() }
        let count = min(inSize - inPosition, size - writePosition)
        if count > 0 { (buffer + writePosition).update(from: input + inPosition, count: count) }
        inPosition += count
        writePosition += count
        (buffer + writePosition).update(repeating: 0, count: Self.compareSlack)
        if finishing && inPosition == inSize {
            isFinishing = true
            readLimit = writePosition
        } else if writePosition > keepSizeAfter {
            readLimit = writePosition - keepSizeAfter
        }
        if pending > 0 && readPosition < readLimit {
            let amount = pending
            pending = 0
            readPosition -= amount
            skip(amount)
        }
    }

    private func moveWindow() {
        let moveOffset = (readPosition - keepSizeBefore) & ~15
        let moveSize = writePosition - moveOffset
        buffer.update(from: buffer + moveOffset, count: moveSize)
        offset += moveOffset
        readPosition -= moveOffset
        readLimit -= moveOffset
        writePosition -= moveOffset
    }

    private func normalize() {
        let subtract = UInt32.max - UInt32(cyclicSize)
        for index in 0..<hashCount {
            hash[index] = hash[index] <= subtract ? 0 : hash[index] - subtract
        }
        for index in 0..<sonCount {
            son[index] = son[index] <= subtract ? 0 : son[index] - subtract
        }
        offset -= Int(subtract)
    }

    @inline(__always)
    private func movePosition() {
        cyclicPosition += 1
        if cyclicPosition == cyclicSize { cyclicPosition = 0 }
        readPosition += 1
        if readPosition + offset == Int(UInt32.max) { normalize() }
    }

    // MARK: bt4

    /// `lzma_mf_find`: searches the next position; returns the number of
    /// matches and the longest length (a nice-length match extended up to
    /// 273 bytes).
    func find() -> (count: Int, longest: Int) {
        let count = findMatches()
        var longest = 0
        if count > 0 {
            longest = matchLengths[count - 1]
            if longest == Self.niceLength {
                let limit = min(available + 1, Self.matchLengthMax)
                let current = readPosition - 1
                longest = matchLength(current, current - matchDistances[count - 1] - 1, from: longest, limit: limit)
            }
        }
        readAhead += 1
        return (count, longest)
    }

    /// `mf_skip`: inserts the next `amount` positions without searching.
    func skipAhead(_ amount: Int) {
        guard amount != 0 else { return }
        skip(amount)
        readAhead += amount
    }

    @inline(__always)
    private func hashes(_ current: Int) -> (Int, Int, Int) {
        let mixed = crc[Int(buffer[current])] ^ UInt32(buffer[current + 1])
        let third = UInt32(buffer[current + 2]) << 8
        return (Int(mixed & 0x3ff), Int((mixed ^ third) & 0xffff),
                Int((mixed ^ third ^ (crc[Int(buffer[current + 3])] << 5)) & hashMask))
    }

    /// `lzma_mf_bt4_find`.
    private func findMatches() -> Int {
        var limit = available
        if Self.niceLength <= limit {
            limit = Self.niceLength
        } else if limit < 4 {
            readPosition += 1
            pending += 1
            return 0
        }
        let current = readPosition
        let position = readPosition + offset
        let (hash2, hash3, hash4) = hashes(current)
        var delta2 = position - Int(hash[hash2])
        let delta3 = position - Int(hash[Self.hash3Base + hash3])
        let candidate = Int(hash[Self.hash4Base + hash4])
        hash[hash2] = UInt32(position)
        hash[Self.hash3Base + hash3] = UInt32(position)
        hash[Self.hash4Base + hash4] = UInt32(position)
        var best = 1
        var count = 0
        if delta2 < cyclicSize && buffer[current - delta2] == buffer[current] {
            best = 2
            matchLengths[0] = 2
            matchDistances[0] = delta2 - 1
            count = 1
        }
        if delta2 != delta3 && delta3 < cyclicSize && buffer[current - delta3] == buffer[current] {
            best = 3
            matchDistances[count] = delta3 - 1
            count += 1
            delta2 = delta3
        }
        if count != 0 {
            best = matchLength(current, current - delta2, from: best, limit: limit)
            matchLengths[count - 1] = best
            if best == limit {
                insert(limit: limit, position: position, current: current, candidate: candidate)
                movePosition()
                return count
            }
        }
        count = search(limit: limit, position: position, current: current, candidate: candidate,
                       best: max(best, 3), count: count)
        movePosition()
        return count
    }

    /// `lzma_mf_bt4_skip`.
    private func skip(_ amount: Int) {
        for _ in 0..<amount {
            var limit = available
            if Self.niceLength <= limit {
                limit = Self.niceLength
            } else if limit < 4 {
                readPosition += 1
                pending += 1
                continue
            }
            let current = readPosition
            let position = readPosition + offset
            let (hash2, hash3, hash4) = hashes(current)
            let candidate = Int(hash[Self.hash4Base + hash4])
            hash[hash2] = UInt32(position)
            hash[Self.hash3Base + hash3] = UInt32(position)
            hash[Self.hash4Base + hash4] = UInt32(position)
            insert(limit: limit, position: position, current: current, candidate: candidate)
            movePosition()
        }
    }

    /// `bt_find_func`: walks and re-roots the binary tree, appending matches
    /// longer than `best`; returns the new match count.
    private func search(limit: Int, position: Int, current: Int, candidate start: Int, best: Int, count: Int) -> Int {
        var pointer0 = (cyclicPosition << 1) + 1
        var pointer1 = cyclicPosition << 1
        var length0 = 0
        var length1 = 0
        var remaining = Self.depth
        var candidate = start
        var best = best
        var count = count
        while true {
            let delta = position - candidate
            if remaining == 0 || delta >= cyclicSize {
                son[pointer0] = 0
                son[pointer1] = 0
                return count
            }
            remaining -= 1
            let pair = (cyclicPosition - delta + (delta > cyclicPosition ? cyclicSize : 0)) << 1
            let earlier = current - delta
            var length = min(length0, length1)
            if buffer[earlier + length] == buffer[current + length] {
                length = matchLength(earlier, current, from: length + 1, limit: limit)
                if best < length {
                    best = length
                    matchLengths[count] = length
                    matchDistances[count] = delta - 1
                    count += 1
                    if length == limit {
                        son[pointer1] = son[pair]
                        son[pointer0] = son[pair + 1]
                        return count
                    }
                }
            }
            if buffer[earlier + length] < buffer[current + length] {
                son[pointer1] = UInt32(candidate)
                pointer1 = pair + 1
                candidate = Int(son[pointer1])
                length1 = length
            } else {
                son[pointer0] = UInt32(candidate)
                pointer0 = pair
                candidate = Int(son[pointer0])
                length0 = length
            }
        }
    }

    /// `bt_skip_func`: re-roots the tree at the current position.
    private func insert(limit: Int, position: Int, current: Int, candidate start: Int) {
        var pointer0 = (cyclicPosition << 1) + 1
        var pointer1 = cyclicPosition << 1
        var length0 = 0
        var length1 = 0
        var remaining = Self.depth
        var candidate = start
        while true {
            let delta = position - candidate
            if remaining == 0 || delta >= cyclicSize {
                son[pointer0] = 0
                son[pointer1] = 0
                return
            }
            remaining -= 1
            let pair = (cyclicPosition - delta + (delta > cyclicPosition ? cyclicSize : 0)) << 1
            let earlier = current - delta
            var length = min(length0, length1)
            if buffer[earlier + length] == buffer[current + length] {
                length = matchLength(earlier, current, from: length + 1, limit: limit)
                if length == limit {
                    son[pointer1] = son[pair]
                    son[pointer0] = son[pair + 1]
                    return
                }
            }
            if buffer[earlier + length] < buffer[current + length] {
                son[pointer1] = UInt32(candidate)
                pointer1 = pair + 1
                candidate = Int(son[pointer1])
                length1 = length
            } else {
                son[pointer0] = UInt32(candidate)
                pointer0 = pair
                candidate = Int(son[pointer0])
                length0 = length
            }
        }
    }
}

// MARK: - LZ encoder and LZMA2 chunker

/// liblzma's `lz_encode` over the LZMA2 encoder (`lzma2_encode`).
private final class LZMA2WindowCoder {
    static let chunkMax = 1 << 16
    static let uncompressedMax = 1 << 21
    static let headerMax = 6
    static let uncompressedHeaderSize = 3

    private enum Sequence { case start, lzmaEncode, lzmaCopy, uncompressedHeader, uncompressedCopy }

    private let finder = LZMAStreamMatchFinder()
    private let lzma: LZMASymbolEncoder
    private var sequence = Sequence.start
    private var needProperties = true
    private var needStateReset = false
    private var needDictionaryReset = true
    private var uncompressedSize = 0
    private var compressedSize = 0
    private var bufferPosition = 0
    private let buffer: UnsafeMutablePointer<UInt8>

    init() {
        lzma = LZMASymbolEncoder(finder: finder)
        buffer = .allocate(capacity: Self.headerMax + Self.chunkMax)
        buffer.initialize(repeating: 0, count: Self.headerMax + Self.chunkMax)
    }

    deinit { buffer.deallocate() }

    /// `lz_encode`; returns true once the LZMA2 end marker was written.
    func encode(
        input: UnsafePointer<UInt8>, inPosition: inout Int, inSize: Int,
        output: UnsafeMutablePointer<UInt8>, outPosition: inout Int, outSize: Int, finishing: Bool
    ) -> Bool {
        while outPosition < outSize && (inPosition < inSize || finishing) {
            if !finder.isFinishing && finder.readPosition >= finder.readLimit {
                finder.fill(input: input, inPosition: &inPosition, inSize: inSize, finishing: finishing)
            }
            if encodeChunks(output: output, outPosition: &outPosition, outSize: outSize) {
                finder.isFinishing = false
                return true
            }
        }
        return false
    }

    /// `lzma2_encode`; returns true at the end of the data.
    private func encodeChunks(output: UnsafeMutablePointer<UInt8>, outPosition: inout Int, outSize: Int) -> Bool {
        while outPosition < outSize {
            switch sequence {
            case .start:
                if finder.unencoded == 0 {
                    if finder.isFinishing {
                        output[outPosition] = 0
                        outPosition += 1
                    }
                    return finder.isFinishing
                }
                if needStateReset { lzma.reset() }
                uncompressedSize = 0
                compressedSize = 0
                sequence = .lzmaEncode
            case .lzmaEncode:
                let left = Self.uncompressedMax - uncompressedSize
                let limit = left < LZMAStreamMatchFinder.matchLengthMax
                    ? 0 : finder.readPosition - finder.readAhead + left - LZMAStreamMatchFinder.matchLengthMax
                let readStart = finder.readPosition - finder.readAhead
                let chunkEnded = lzma.encode(
                    output: buffer + Self.headerMax, outPosition: &compressedSize, outSize: Self.chunkMax, limit: limit)
                uncompressedSize += finder.readPosition - finder.readAhead - readStart
                if !chunkEnded { return false }
                if compressedSize >= uncompressedSize {
                    uncompressedSize += finder.readAhead
                    finder.readAhead = 0
                    writeUncompressedHeader()
                    needStateReset = true
                    sequence = .uncompressedHeader
                } else {
                    writeCompressedHeader()
                    sequence = .lzmaCopy
                }
            case .lzmaCopy:
                let count = min(compressedSize - bufferPosition, outSize - outPosition)
                (output + outPosition).update(from: buffer + bufferPosition, count: count)
                bufferPosition += count
                outPosition += count
                if bufferPosition != compressedSize { return false }
                sequence = .start
            case .uncompressedHeader:
                let count = min(Self.uncompressedHeaderSize - bufferPosition, outSize - outPosition)
                (output + outPosition).update(from: buffer + bufferPosition, count: count)
                bufferPosition += count
                outPosition += count
                if bufferPosition != Self.uncompressedHeaderSize { return false }
                sequence = .uncompressedCopy
            case .uncompressedCopy:
                let count = min(outSize - outPosition, uncompressedSize)
                (output + outPosition).update(from: finder.buffer + finder.readPosition - uncompressedSize, count: count)
                outPosition += count
                uncompressedSize -= count
                if uncompressedSize != 0 { return false }
                sequence = .start
            }
        }
        return false
    }

    /// `lzma2_header_lzma`: control (with resets), sizes and, on the first
    /// compressed chunk, the properties byte 0x5D (lc 3, lp 0, pb 2).
    private func writeCompressedHeader() {
        var position: Int
        if needProperties {
            position = 0
            buffer[position] = needDictionaryReset ? 0xe0 : 0xc0
        } else {
            position = 1
            buffer[position] = needStateReset ? 0xa0 : 0x80
        }
        bufferPosition = position
        var size = uncompressedSize - 1
        buffer[position] &+= UInt8(truncatingIfNeeded: size >> 16)
        buffer[position + 1] = UInt8(truncatingIfNeeded: size >> 8)
        buffer[position + 2] = UInt8(truncatingIfNeeded: size)
        size = compressedSize - 1
        buffer[position + 3] = UInt8(truncatingIfNeeded: size >> 8)
        buffer[position + 4] = UInt8(truncatingIfNeeded: size)
        position += 5
        if needProperties { buffer[position] = (2 * 5 + 0) * 9 + 3 }
        needProperties = false
        needStateReset = false
        needDictionaryReset = false
        compressedSize += Self.headerMax
    }

    /// `lzma2_header_uncompressed`.
    private func writeUncompressedHeader() {
        buffer[0] = needDictionaryReset ? 1 : 2
        needDictionaryReset = false
        buffer[1] = UInt8(truncatingIfNeeded: (uncompressedSize - 1) >> 8)
        buffer[2] = UInt8(truncatingIfNeeded: uncompressedSize - 1)
        bufferPosition = 0
    }
}

// MARK: - LZMA symbol encoder

/// liblzma's LZMA1 encoder in normal mode (`lzma_lzma_encode`,
/// `lzma_lzma_optimum_normal`) with lc 3, lp 0, pb 2 and its queued range
/// coder: symbols are queued with their probabilities and coded after the
/// parse step, so prices see probabilities before the queued updates.
private final class LZMASymbolEncoder {
    private static let literalStates = 7
    private static let reps = 4
    private static let infinityPrice = 1 << 30
    private static let literalBack = Int(UInt32.max)
    private static let fullDistances = 128
    private static let distanceModelStart = 4
    private static let distanceModelEnd = 14
    private static let alignSize = 16
    private static let distanceTableSize = 46
    private static let lengthTableSize = LZMAStreamMatchFinder.niceLength + 1 - 2
    private static let symbolCapacity = 64

    // Probability table layout.
    private static let isMatchBase = 0x300 * 8
    private static let isRepBase = isMatchBase + 12 * 16
    private static let isRep0Base = isRepBase + 12
    private static let isRep1Base = isRep0Base + 12
    private static let isRep2Base = isRep1Base + 12
    private static let isRep0LongBase = isRep2Base + 12
    private static let distanceSlotBase = isRep0LongBase + 12 * 16
    private static let distanceSpecialBase = distanceSlotBase + 4 * 64
    private static let alignBase = distanceSpecialBase + fullDistances - distanceModelEnd
    private static let matchLengthBase = alignBase + alignSize
    private static let repLengthBase = matchLengthBase + 2 + 2 * 16 * 8 + 256
    private static let probabilityCount = repLengthBase + 2 + 2 * 16 * 8 + 256

    private enum RangeSymbol: UInt8 { case bit0, bit1, direct0, direct1, flush }

    private let finder: LZMAStreamMatchFinder
    private let probabilities: UnsafeMutablePointer<UInt16>
    private let priceTable: UnsafeMutablePointer<Int>

    // Range coder.
    private var low: UInt64 = 0
    private var cacheSize = 1
    private var range: UInt32 = 0xffff_ffff
    private var cache: UInt8 = 0
    private var symbolCount = 0
    private var symbolPosition = 0
    private let symbolKinds: UnsafeMutablePointer<RangeSymbol>
    private let symbolProbabilities: UnsafeMutablePointer<Int>

    private var uncompressedSize = 0
    private var isInitialized = false
    private var state = 0
    private var repDistances = (0, 0, 0, 0)
    private var matchCount = 0
    private var longestMatchLength = 0

    // Length encoders: prices [posState * lengthTableSize + length - 2].
    private let matchLengthPrices: UnsafeMutablePointer<Int>
    private let repLengthPrices: UnsafeMutablePointer<Int>
    private var matchLengthCounters = (0, 0, 0, 0)
    private var repLengthCounters = (0, 0, 0, 0)

    private let distanceSlotPrices: UnsafeMutablePointer<Int>
    private let distancePrices: UnsafeMutablePointer<Int>
    private let alignPrices: UnsafeMutablePointer<Int>
    private var matchPriceCount = 0
    private var alignPriceCount = 0

    // Optimal parse nodes.
    private var optimumEnd = 0
    private var optimumCurrent = 0
    private let nodeState: UnsafeMutablePointer<Int>
    private let nodePreviousIsLiteral: UnsafeMutablePointer<Bool>
    private let nodePreviousTwo: UnsafeMutablePointer<Bool>
    private let nodePositionBeforeTwo: UnsafeMutablePointer<Int>
    private let nodeBackBeforeTwo: UnsafeMutablePointer<Int>
    private let nodePrice: UnsafeMutablePointer<Int>
    private let nodePrevious: UnsafeMutablePointer<Int>
    private let nodeBack: UnsafeMutablePointer<Int>
    private let nodeReps: UnsafeMutablePointer<Int>

    init(finder: LZMAStreamMatchFinder) {
        self.finder = finder
        func buffer<T>(_ count: Int, _ value: T) -> UnsafeMutablePointer<T> {
            let pointer = UnsafeMutablePointer<T>.allocate(capacity: count)
            pointer.initialize(repeating: value, count: count)
            return pointer
        }
        probabilities = buffer(Self.probabilityCount, 1024)
        priceTable = buffer(128, 0)
        for index in stride(from: 8, to: 2048, by: 16) {
            var w = index
            var bits = 0
            for _ in 0..<4 {
                w *= w
                bits <<= 1
                while w >= 1 << 16 {
                    w >>= 1
                    bits += 1
                }
            }
            priceTable[index >> 4] = (11 << 4) - 15 - bits
        }
        symbolKinds = buffer(Self.symbolCapacity, .flush)
        symbolProbabilities = buffer(Self.symbolCapacity, 0)
        matchLengthPrices = buffer(16 * Self.lengthTableSize, 0)
        repLengthPrices = buffer(16 * Self.lengthTableSize, 0)
        distanceSlotPrices = buffer(4 * 64, 0)
        distancePrices = buffer(4 * Self.fullDistances, 0)
        alignPrices = buffer(Self.alignSize, 0)
        let count = LZMAStreamMatchFinder.optimumCount
        nodeState = buffer(count, 0)
        nodePreviousIsLiteral = buffer(count, false)
        nodePreviousTwo = buffer(count, false)
        nodePositionBeforeTwo = buffer(count, 0)
        nodeBackBeforeTwo = buffer(count, 0)
        nodePrice = buffer(count, 0)
        nodePrevious = buffer(count, 0)
        nodeBack = buffer(count, 0)
        nodeReps = buffer(count * Self.reps, 0)
        reset()
    }

    deinit {
        probabilities.deallocate()
        priceTable.deallocate()
        symbolKinds.deallocate()
        symbolProbabilities.deallocate()
        matchLengthPrices.deallocate()
        repLengthPrices.deallocate()
        distanceSlotPrices.deallocate()
        distancePrices.deallocate()
        alignPrices.deallocate()
        nodeState.deallocate()
        nodePreviousIsLiteral.deallocate()
        nodePreviousTwo.deallocate()
        nodePositionBeforeTwo.deallocate()
        nodeBackBeforeTwo.deallocate()
        nodePrice.deallocate()
        nodePrevious.deallocate()
        nodeBack.deallocate()
        nodeReps.deallocate()
    }

    /// `lzma_lzma_encoder_reset` (the position and initialization survive).
    func reset() {
        resetRangeCoder()
        state = 0
        repDistances = (0, 0, 0, 0)
        probabilities.update(repeating: 1024, count: Self.probabilityCount)
        for positionState in 0..<4 {
            updateLengthPrices(base: Self.matchLengthBase, prices: matchLengthPrices, positionState)
            updateLengthPrices(base: Self.repLengthBase, prices: repLengthPrices, positionState)
        }
        matchLengthCounters = (Self.lengthTableSize, Self.lengthTableSize, Self.lengthTableSize, Self.lengthTableSize)
        repLengthCounters = matchLengthCounters
        matchPriceCount = Int(UInt32.max / 2)
        alignPriceCount = Int(UInt32.max / 2)
        optimumEnd = 0
        optimumCurrent = 0
    }

    // MARK: Range coder

    private func resetRangeCoder() {
        low = 0
        cacheSize = 1
        range = 0xffff_ffff
        cache = 0
        symbolCount = 0
        symbolPosition = 0
    }

    private var rangePending: Int { cacheSize + 5 - 1 }

    @inline(__always)
    private func queueBit(_ probability: Int, _ bit: Int) {
        symbolKinds[symbolCount] = bit == 0 ? .bit0 : .bit1
        symbolProbabilities[symbolCount] = probability
        symbolCount += 1
    }

    private func queueTree(_ base: Int, _ bitCount: Int, _ symbol: Int) {
        var model = 1
        var remaining = bitCount
        repeat {
            remaining -= 1
            let bit = (symbol >> remaining) & 1
            queueBit(base + model, bit)
            model = (model << 1) + bit
        } while remaining != 0
    }

    private func queueReverseTree(_ base: Int, _ bitCount: Int, _ symbol: Int) {
        var model = 1
        var symbol = symbol
        var remaining = bitCount
        repeat {
            let bit = symbol & 1
            symbol >>= 1
            queueBit(base + model, bit)
            model = (model << 1) + bit
            remaining -= 1
        } while remaining != 0
    }

    private func queueDirect(_ value: Int, _ bitCount: Int) {
        var remaining = bitCount
        repeat {
            remaining -= 1
            symbolKinds[symbolCount] = (value >> remaining) & 1 == 0 ? .direct0 : .direct1
            symbolCount += 1
        } while remaining != 0
    }

    private func queueFlush() {
        for _ in 0..<5 {
            symbolKinds[symbolCount] = .flush
            symbolCount += 1
        }
    }

    /// `rc_shift_low`; returns true when the output is full.
    private func shiftLow(_ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int) -> Bool {
        if UInt32(truncatingIfNeeded: low) < 0xff00_0000 || low >> 32 != 0 {
            repeat {
                if outPosition == outSize { return true }
                output[outPosition] = cache &+ UInt8(truncatingIfNeeded: low >> 32)
                outPosition += 1
                cache = 0xff
                cacheSize -= 1
            } while cacheSize != 0
            cache = UInt8(truncatingIfNeeded: low >> 24)
        }
        cacheSize += 1
        low = (low & 0x00ff_ffff) << 8
        return false
    }

    /// `rc_encode`: codes the queued symbols; returns true when the output
    /// is full.
    private func rangeEncode(_ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int) -> Bool {
        while symbolPosition < symbolCount {
            if range < 1 << 24 {
                if shiftLow(output, &outPosition, outSize) { return true }
                range <<= 8
            }
            switch symbolKinds[symbolPosition] {
            case .bit0:
                let index = symbolProbabilities[symbolPosition]
                let probability = UInt32(probabilities[index])
                range = (range >> 11) &* probability
                probabilities[index] = UInt16(probability + ((2048 - probability) >> 5))
            case .bit1:
                let index = symbolProbabilities[symbolPosition]
                let probability = UInt32(probabilities[index])
                let bound = probability &* (range >> 11)
                low += UInt64(bound)
                range -= bound
                probabilities[index] = UInt16(probability - (probability >> 5))
            case .direct0:
                range >>= 1
            case .direct1:
                range >>= 1
                low += UInt64(range)
            case .flush:
                range = 0xffff_ffff
                repeat {
                    if shiftLow(output, &outPosition, outSize) { return true }
                    symbolPosition += 1
                } while symbolPosition < symbolCount
                resetRangeCoder()
                return false
            }
            symbolPosition += 1
        }
        symbolCount = 0
        symbolPosition = 0
        return false
    }

    // MARK: Encode loop

    /// `lzma_lzma_encode` with an LZMA2 limit; returns true when the chunk
    /// is complete and flushed.
    func encode(output: UnsafeMutablePointer<UInt8>, outPosition: inout Int, outSize: Int, limit: Int) -> Bool {
        if !isInitialized && !encodeFirstLiteral() { return false }
        if rangeEncode(output, &outPosition, outSize) { return false }
        while true {
            if finder.readPosition - finder.readAhead >= limit
                || outPosition + rangePending >= LZMA2WindowCoder.chunkMax - LZMAStreamMatchFinder.loopInputMax {
                break
            }
            if finder.readPosition >= finder.readLimit {
                if !finder.isFinishing { return false }
                if finder.readAhead == 0 { break }
            }
            let position = uncompressedSize & 0xffff_ffff
            let (back, length) = optimumNormal(position: position)
            encodeSymbol(back: back, length: length, position: position)
            uncompressedSize += length
            if rangeEncode(output, &outPosition, outSize) { return false }
        }
        queueFlush()
        if rangeEncode(output, &outPosition, outSize) { return false }
        return true
    }

    /// `encode_init`: the first byte is always a literal.
    private func encodeFirstLiteral() -> Bool {
        if finder.readPosition == finder.readLimit {
            if !finder.isFinishing { return false }
        } else {
            finder.skipAhead(1)
            finder.readAhead = 0
            queueBit(Self.isMatchBase, 0)
            queueTree(0, 8, Int(finder.buffer[0]))
            uncompressedSize += 1
        }
        isInitialized = true
        return true
    }

    private static func afterLiteral(_ state: Int) -> Int { state <= 3 ? 0 : state <= 9 ? state - 3 : state - 6 }
    private static func afterMatch(_ state: Int) -> Int { state < literalStates ? 7 : 10 }
    private static func afterLongRep(_ state: Int) -> Int { state < literalStates ? 8 : 11 }
    private static func afterShortRep(_ state: Int) -> Int { state < literalStates ? 9 : 11 }

    private static func distanceSlot(_ distance: Int) -> Int {
        guard distance >= 4 else { return distance }
        let top = Int.bitWidth - 1 - distance.leadingZeroBitCount
        return 2 * top + ((distance >> (top - 1)) & 1)
    }

    @inline(__always)
    private func rep(_ index: Int) -> Int {
        switch index {
        case 0: repDistances.0
        case 1: repDistances.1
        case 2: repDistances.2
        default: repDistances.3
        }
    }

    private func encodeSymbol(back: Int, length: Int, position: Int) {
        let positionState = position & 3
        if back == Self.literalBack {
            queueBit(Self.isMatchBase + state * 16 + positionState, 0)
            let current = finder.readPosition - finder.readAhead
            let base = Int(finder.buffer[current - 1] >> 5) * 0x300
            let byte = Int(finder.buffer[current])
            if state < Self.literalStates {
                queueTree(base, 8, byte)
            } else {
                var match = Int(finder.buffer[current - repDistances.0 - 1])
                var offset = 0x100
                var symbol = byte + 0x100
                repeat {
                    match <<= 1
                    let index = offset + (match & offset) + (symbol >> 8)
                    queueBit(base + index, (symbol >> 7) & 1)
                    symbol <<= 1
                    offset &= ~(match ^ symbol)
                } while symbol < 1 << 16
            }
            state = Self.afterLiteral(state)
        } else {
            queueBit(Self.isMatchBase + state * 16 + positionState, 1)
            if back < Self.reps {
                queueBit(Self.isRepBase + state, 1)
                encodeRepMatch(positionState: positionState, rep: back, length: length)
            } else {
                queueBit(Self.isRepBase + state, 0)
                encodeMatch(positionState: positionState, distance: back - Self.reps, length: length)
            }
        }
        finder.readAhead -= length
    }

    private func encodeLength(repeated: Bool, positionState: Int, length: Int) {
        let base = repeated ? Self.repLengthBase : Self.matchLengthBase
        var value = length - 2
        if value < 8 {
            queueBit(base, 0)
            queueTree(base + 2 + positionState * 8, 3, value)
        } else {
            queueBit(base, 1)
            value -= 8
            if value < 8 {
                queueBit(base + 1, 0)
                queueTree(base + 2 + 128 + positionState * 8, 3, value)
            } else {
                queueBit(base + 1, 1)
                queueTree(base + 2 + 256, 8, value - 8)
            }
        }
        let prices = repeated ? repLengthPrices : matchLengthPrices
        let remaining = repeated ? decrementCounter(&repLengthCounters, positionState)
            : decrementCounter(&matchLengthCounters, positionState)
        if remaining == 0 {
            updateLengthPrices(base: base, prices: prices, positionState)
            if repeated {
                setCounter(&repLengthCounters, positionState, Self.lengthTableSize)
            } else {
                setCounter(&matchLengthCounters, positionState, Self.lengthTableSize)
            }
        }
    }

    private func decrementCounter(_ counters: inout (Int, Int, Int, Int), _ index: Int) -> Int {
        switch index {
        case 0: counters.0 -= 1; return counters.0
        case 1: counters.1 -= 1; return counters.1
        case 2: counters.2 -= 1; return counters.2
        default: counters.3 -= 1; return counters.3
        }
    }

    private func setCounter(_ counters: inout (Int, Int, Int, Int), _ index: Int, _ value: Int) {
        switch index {
        case 0: counters.0 = value
        case 1: counters.1 = value
        case 2: counters.2 = value
        default: counters.3 = value
        }
    }

    /// `length_update_prices`.
    private func updateLengthPrices(base: Int, prices: UnsafeMutablePointer<Int>, _ positionState: Int) {
        let a0 = price0(probabilities[base])
        let a1 = price1(probabilities[base])
        let b0 = a1 + price0(probabilities[base + 1])
        let b1 = a1 + price1(probabilities[base + 1])
        let row = prices + positionState * Self.lengthTableSize
        for index in 0..<Self.lengthTableSize {
            row[index] = index < 8
                ? a0 + treePrice(base + 2 + positionState * 8, 3, index)
                : index < 16
                    ? b0 + treePrice(base + 2 + 128 + positionState * 8, 3, index - 8)
                    : b1 + treePrice(base + 2 + 256, 8, index - 16)
        }
    }

    private func encodeMatch(positionState: Int, distance: Int, length: Int) {
        state = Self.afterMatch(state)
        encodeLength(repeated: false, positionState: positionState, length: length)
        let slot = Self.distanceSlot(distance)
        let distanceState = length < 6 ? length - 2 : 3
        queueTree(Self.distanceSlotBase + distanceState * 64, 6, slot)
        if slot >= Self.distanceModelStart {
            let footerBits = (slot >> 1) - 1
            let base = (2 | (slot & 1)) << footerBits
            let reduced = distance - base
            if slot < Self.distanceModelEnd {
                queueReverseTree(Self.distanceSpecialBase + base - slot - 1, footerBits, reduced)
            } else {
                queueDirect(reduced >> 4, footerBits - 4)
                queueReverseTree(Self.alignBase, 4, reduced & 15)
                alignPriceCount += 1
            }
        }
        repDistances = (distance, repDistances.0, repDistances.1, repDistances.2)
        matchPriceCount += 1
    }

    private func encodeRepMatch(positionState: Int, rep index: Int, length: Int) {
        if index == 0 {
            queueBit(Self.isRep0Base + state, 0)
            queueBit(Self.isRep0LongBase + state * 16 + positionState, length != 1 ? 1 : 0)
        } else {
            let distance = rep(index)
            queueBit(Self.isRep0Base + state, 1)
            if index == 1 {
                queueBit(Self.isRep1Base + state, 0)
                repDistances = (distance, repDistances.0, repDistances.2, repDistances.3)
            } else {
                queueBit(Self.isRep1Base + state, 1)
                queueBit(Self.isRep2Base + state, index - 2)
                repDistances = index == 2
                    ? (distance, repDistances.0, repDistances.1, repDistances.3)
                    : (distance, repDistances.0, repDistances.1, repDistances.2)
            }
        }
        if length == 1 {
            state = Self.afterShortRep(state)
        } else {
            encodeLength(repeated: true, positionState: positionState, length: length)
            state = Self.afterLongRep(state)
        }
    }

    // MARK: Prices

    @inline(__always) private func price0(_ probability: UInt16) -> Int { priceTable[Int(probability) >> 4] }
    @inline(__always) private func price1(_ probability: UInt16) -> Int { priceTable[(Int(probability) ^ 2047) >> 4] }
    @inline(__always) private func price(_ probability: UInt16, _ bit: Int) -> Int {
        bit == 0 ? price0(probability) : price1(probability)
    }

    private func treePrice(_ base: Int, _ bitCount: Int, _ symbol: Int) -> Int {
        var total = 0
        var node = symbol + (1 << bitCount)
        repeat {
            let bit = node & 1
            node >>= 1
            total += price(probabilities[base + node], bit)
        } while node != 1
        return total
    }

    private func reverseTreePrice(_ base: Int, _ bitCount: Int, _ symbol: Int) -> Int {
        var total = 0
        var model = 1
        var symbol = symbol
        for _ in 0..<bitCount {
            let bit = symbol & 1
            symbol >>= 1
            total += price(probabilities[base + model], bit)
            model = (model << 1) + bit
        }
        return total
    }

    private func literalPrice(previous: UInt8, matchMode: Bool, matchByte: UInt8, byte: UInt8) -> Int {
        let base = Int(previous >> 5) * 0x300
        guard matchMode else { return treePrice(base, 8, Int(byte)) }
        var total = 0
        var offset = 0x100
        var symbol = Int(byte) + 0x100
        var match = Int(matchByte)
        repeat {
            match <<= 1
            let index = offset + (match & offset) + (symbol >> 8)
            total += price(probabilities[base + index], (symbol >> 7) & 1)
            symbol <<= 1
            offset &= ~(match ^ symbol)
        } while symbol < 1 << 16
        return total
    }

    @inline(__always)
    private func lengthPrice(repeated: Bool, _ length: Int, _ positionState: Int) -> Int {
        (repeated ? repLengthPrices : matchLengthPrices)[positionState * Self.lengthTableSize + length - 2]
    }

    private func shortRepPrice(_ state: Int, _ positionState: Int) -> Int {
        price0(probabilities[Self.isRep0Base + state]) + price0(probabilities[Self.isRep0LongBase + state * 16 + positionState])
    }

    private func pureRepPrice(_ index: Int, _ state: Int, _ positionState: Int) -> Int {
        if index == 0 {
            return price0(probabilities[Self.isRep0Base + state])
                + price1(probabilities[Self.isRep0LongBase + state * 16 + positionState])
        }
        let total = price1(probabilities[Self.isRep0Base + state])
        if index == 1 { return total + price0(probabilities[Self.isRep1Base + state]) }
        return total + price1(probabilities[Self.isRep1Base + state]) + price(probabilities[Self.isRep2Base + state], index - 2)
    }

    private func repPrice(_ index: Int, _ length: Int, _ state: Int, _ positionState: Int) -> Int {
        lengthPrice(repeated: true, length, positionState) + pureRepPrice(index, state, positionState)
    }

    private func distanceLengthPrice(_ distance: Int, _ length: Int, _ positionState: Int) -> Int {
        let distanceState = length < 6 ? length - 2 : 3
        let total = distance < Self.fullDistances
            ? distancePrices[distanceState * Self.fullDistances + distance]
            : distanceSlotPrices[distanceState * 64 + Self.distanceSlot(distance)] + alignPrices[distance & 15]
        return total + lengthPrice(repeated: false, length, positionState)
    }

    private func fillDistancePrices() {
        for distanceState in 0..<4 {
            let slotPrices = distanceSlotPrices + distanceState * 64
            for slot in 0..<Self.distanceTableSize {
                slotPrices[slot] = treePrice(Self.distanceSlotBase + distanceState * 64, 6, slot)
            }
            for slot in Self.distanceModelEnd..<Self.distanceTableSize {
                slotPrices[slot] += (((slot >> 1) - 1) - 4) << 4
            }
            for distance in 0..<Self.distanceModelStart {
                distancePrices[distanceState * Self.fullDistances + distance] = slotPrices[distance]
            }
        }
        for distance in Self.distanceModelStart..<Self.fullDistances {
            let slot = Self.distanceSlot(distance)
            let footerBits = (slot >> 1) - 1
            let base = (2 | (slot & 1)) << footerBits
            let total = reverseTreePrice(Self.distanceSpecialBase + base - slot - 1, footerBits, distance - base)
            for distanceState in 0..<4 {
                distancePrices[distanceState * Self.fullDistances + distance] = total + distanceSlotPrices[distanceState * 64 + slot]
            }
        }
        matchPriceCount = 0
    }

    private func fillAlignPrices() {
        for index in 0..<Self.alignSize { alignPrices[index] = reverseTreePrice(Self.alignBase, 4, index) }
        alignPriceCount = 0
    }

    // MARK: Optimal parse

    @inline(__always)
    private func setNode(_ index: Int, price: Int, previous: Int, back: Int, previousIsLiteral: Bool) {
        nodePrice[index] = price
        nodePrevious[index] = previous
        nodeBack[index] = back
        nodePreviousIsLiteral[index] = previousIsLiteral
    }

    @inline(__always)
    private func extendEnd(_ end: inout Int, to target: Int) {
        while end < target {
            end += 1
            nodePrice[end] = Self.infinityPrice
        }
    }

    /// `lzma_lzma_optimum_normal`: the next (back, length), back
    /// `literalBack` for a literal, 0-3 for a recent distance, distance + 4.
    private func optimumNormal(position: Int) -> (back: Int, length: Int) {
        if optimumEnd != optimumCurrent {
            let length = nodePrevious[optimumCurrent] - optimumCurrent
            let back = nodeBack[optimumCurrent]
            optimumCurrent = nodePrevious[optimumCurrent]
            return (back, length)
        }
        if finder.readAhead == 0 {
            if matchPriceCount >= 1 << 7 { fillDistancePrices() }
            if alignPriceCount >= Self.alignSize { fillAlignPrices() }
        }
        var end: Int
        switch firstStep(position: position) {
        case .decided(let back, let length): return (back, length)
        case .parse(let parseEnd): end = parseEnd
        }
        var reps = [repDistances.0, repDistances.1, repDistances.2, repDistances.3]
        var current = 1
        while current < end {
            let found = finder.find()
            matchCount = found.count
            longestMatchLength = found.longest
            if longestMatchLength >= LZMAStreamMatchFinder.niceLength { break }
            end = laterStep(&reps, buffer: finder.readPosition - 1, end: end, position: position + current,
                            current: current,
                            availableFull: min(finder.available + 1, LZMAStreamMatchFinder.optimumCount - 1 - current))
            current += 1
        }
        return backward(current)
    }

    private enum FirstStep {
        case decided(back: Int, length: Int)
        case parse(Int)
    }

    @inline(__always)
    private func differ16(_ first: Int, _ second: Int) -> Bool {
        finder.buffer[first] != finder.buffer[second] || finder.buffer[first + 1] != finder.buffer[second + 1]
    }

    /// `helper1`.
    private func firstStep(position: Int) -> FirstStep {
        let mainLength: Int
        if finder.readAhead == 0 {
            let found = finder.find()
            matchCount = found.count
            mainLength = found.longest
        } else {
            mainLength = longestMatchLength
        }
        let available = min(finder.available + 1, LZMAStreamMatchFinder.matchLengthMax)
        if available < 2 { return .decided(back: Self.literalBack, length: 1) }
        let buffer = finder.readPosition - 1
        var repLengths = (0, 0, 0, 0)
        var best = 0
        var bestLength = 0
        for index in 0..<Self.reps {
            let back = buffer - rep(index) - 1
            if differ16(buffer, back) { continue }
            let length = finder.matchLength(buffer, back, from: 2, limit: available)
            switch index {
            case 0: repLengths.0 = length
            case 1: repLengths.1 = length
            case 2: repLengths.2 = length
            default: repLengths.3 = length
            }
            if length > bestLength {
                best = index
                bestLength = length
            }
        }
        if bestLength >= LZMAStreamMatchFinder.niceLength {
            finder.skipAhead(bestLength - 1)
            return .decided(back: best, length: bestLength)
        }
        if mainLength >= LZMAStreamMatchFinder.niceLength {
            finder.skipAhead(mainLength - 1)
            return .decided(back: finder.matchDistances[matchCount - 1] + Self.reps, length: mainLength)
        }
        let byte = finder.buffer[buffer]
        let matchByte = finder.buffer[buffer - repDistances.0 - 1]
        if mainLength < 2 && byte != matchByte && bestLength < 2 {
            return .decided(back: Self.literalBack, length: 1)
        }
        nodeState[0] = state
        let positionState = position & 3
        nodePrice[1] = price0(probabilities[Self.isMatchBase + state * 16 + positionState])
            + literalPrice(previous: finder.buffer[buffer - 1], matchMode: state >= Self.literalStates,
                           matchByte: matchByte, byte: byte)
        nodeBack[1] = Self.literalBack
        nodePreviousIsLiteral[1] = false
        let matchPrice = price1(probabilities[Self.isMatchBase + state * 16 + positionState])
        let repMatchPrice = matchPrice + price1(probabilities[Self.isRepBase + state])
        if matchByte == byte {
            let shortPrice = repMatchPrice + shortRepPrice(state, positionState)
            if shortPrice < nodePrice[1] {
                nodePrice[1] = shortPrice
                nodeBack[1] = 0
                nodePreviousIsLiteral[1] = false
            }
        }
        let end = max(mainLength, bestLength)
        if end < 2 { return .decided(back: nodeBack[1], length: 1) }
        nodePrevious[1] = 0
        nodeReps[0] = repDistances.0
        nodeReps[1] = repDistances.1
        nodeReps[2] = repDistances.2
        nodeReps[3] = repDistances.3
        var length = end
        repeat {
            nodePrice[length] = Self.infinityPrice
            length -= 1
        } while length >= 2
        for index in 0..<Self.reps {
            var repLength: Int
            switch index {
            case 0: repLength = repLengths.0
            case 1: repLength = repLengths.1
            case 2: repLength = repLengths.2
            default: repLength = repLengths.3
            }
            if repLength < 2 { continue }
            let total = repMatchPrice + pureRepPrice(index, state, positionState)
            repeat {
                let candidate = total + lengthPrice(repeated: true, repLength, positionState)
                if candidate < nodePrice[repLength] {
                    setNode(repLength, price: candidate, previous: 0, back: index, previousIsLiteral: false)
                }
                repLength -= 1
            } while repLength >= 2
        }
        let normalMatchPrice = matchPrice + price0(probabilities[Self.isRepBase + state])
        length = repLengths.0 >= 2 ? repLengths.0 + 1 : 2
        if length <= mainLength {
            var index = 0
            while length > finder.matchLengths[index] { index += 1 }
            while true {
                let distance = finder.matchDistances[index]
                let candidate = normalMatchPrice + distanceLengthPrice(distance, length, positionState)
                if candidate < nodePrice[length] {
                    setNode(length, price: candidate, previous: 0, back: distance + Self.reps, previousIsLiteral: false)
                }
                if length == finder.matchLengths[index] {
                    index += 1
                    if index == matchCount { break }
                }
                length += 1
            }
        }
        return .parse(end)
    }

    /// `helper2`: prices the options from node `current`.
    private func laterStep(
        _ reps: inout [Int], buffer: Int, end endIn: Int, position: Int, current: Int, availableFull: Int
    ) -> Int {
        let data = finder.buffer
        var end = endIn
        var count = matchCount
        var newLength = longestMatchLength
        var previous = nodePrevious[current]
        var state: Int
        if nodePreviousIsLiteral[current] {
            previous -= 1
            if nodePreviousTwo[current] {
                state = nodeState[nodePositionBeforeTwo[current]]
                state = nodeBackBeforeTwo[current] < Self.reps ? Self.afterLongRep(state) : Self.afterMatch(state)
            } else {
                state = nodeState[previous]
            }
            state = Self.afterLiteral(state)
        } else {
            state = nodeState[previous]
        }
        if previous == current - 1 {
            state = nodeBack[current] == 0 ? Self.afterShortRep(state) : Self.afterLiteral(state)
        } else {
            let back: Int
            if nodePreviousIsLiteral[current] && nodePreviousTwo[current] {
                previous = nodePositionBeforeTwo[current]
                back = nodeBackBeforeTwo[current]
                state = Self.afterLongRep(state)
            } else {
                back = nodeBack[current]
                state = back < Self.reps ? Self.afterLongRep(state) : Self.afterMatch(state)
            }
            let earlier = previous * Self.reps
            if back < Self.reps {
                reps[0] = nodeReps[earlier + back]
                for index in 1..<Self.reps {
                    reps[index] = index <= back ? nodeReps[earlier + index - 1] : nodeReps[earlier + index]
                }
            } else {
                reps[0] = back - Self.reps
                for index in 1..<Self.reps { reps[index] = nodeReps[earlier + index - 1] }
            }
        }
        nodeState[current] = state
        for index in 0..<Self.reps { nodeReps[current * Self.reps + index] = reps[index] }
        let currentPrice = nodePrice[current]
        let byte = data[buffer]
        let matchByte = data[buffer - reps[0] - 1]
        let positionState = position & 3
        let literalTotal = currentPrice + price0(probabilities[Self.isMatchBase + state * 16 + positionState])
            + literalPrice(previous: data[buffer - 1], matchMode: state >= Self.literalStates, matchByte: matchByte, byte: byte)
        var nextIsLiteral = false
        if literalTotal < nodePrice[current + 1] {
            setNode(current + 1, price: literalTotal, previous: current, back: Self.literalBack, previousIsLiteral: false)
            nextIsLiteral = true
        }
        let matchPrice = currentPrice + price1(probabilities[Self.isMatchBase + state * 16 + positionState])
        let repMatchPrice = matchPrice + price1(probabilities[Self.isRepBase + state])
        if matchByte == byte && !(nodePrevious[current + 1] < current && nodeBack[current + 1] == 0) {
            let shortPrice = repMatchPrice + shortRepPrice(state, positionState)
            if shortPrice <= nodePrice[current + 1] {
                setNode(current + 1, price: shortPrice, previous: current, back: 0, previousIsLiteral: false)
                nextIsLiteral = true
            }
        }
        if availableFull < 2 { return end }
        let nice = LZMAStreamMatchFinder.niceLength
        let available = min(availableFull, nice)

        if !nextIsLiteral && matchByte != byte {
            let back = buffer - reps[0] - 1
            let test = finder.matchLength(buffer, back, from: 1, limit: min(availableFull, nice + 1)) - 1
            if test >= 2 {
                let state2 = Self.afterLiteral(state)
                let nextState = (position + 1) & 3
                let nextRepMatchPrice = literalTotal + price1(probabilities[Self.isMatchBase + state2 * 16 + nextState])
                    + price1(probabilities[Self.isRepBase + state2])
                let offset = current + 1 + test
                extendEnd(&end, to: offset)
                let total = nextRepMatchPrice + repPrice(0, test, state2, nextState)
                if total < nodePrice[offset] {
                    setNode(offset, price: total, previous: current + 1, back: 0, previousIsLiteral: true)
                    nodePreviousTwo[offset] = false
                }
            }
        }

        var startLength = 2
        for index in 0..<Self.reps {
            let back = buffer - reps[index] - 1
            if differ16(buffer, back) { continue }
            var test = finder.matchLength(buffer, back, from: 2, limit: available)
            extendEnd(&end, to: current + test)
            let testLength = test
            let total = repMatchPrice + pureRepPrice(index, state, positionState)
            repeat {
                let candidate = total + lengthPrice(repeated: true, test, positionState)
                if candidate < nodePrice[current + test] {
                    setNode(current + test, price: candidate, previous: current, back: index, previousIsLiteral: false)
                }
                test -= 1
            } while test >= 2
            test = testLength
            if index == 0 { startLength = test + 1 }
            var test2 = test + 1
            let limit = min(availableFull, test2 + nice)
            if test2 < limit { test2 = finder.matchLength(buffer, back, from: test2, limit: limit) }
            test2 -= test + 1
            if test2 >= 2 {
                var state2 = Self.afterLongRep(state)
                var nextState = (position + test) & 3
                let withLiteral = total + lengthPrice(repeated: true, test, positionState)
                    + price0(probabilities[Self.isMatchBase + state2 * 16 + nextState])
                    + literalPrice(previous: data[buffer + test - 1], matchMode: true,
                                   matchByte: data[back + test], byte: data[buffer + test])
                state2 = Self.afterLiteral(state2)
                nextState = (position + test + 1) & 3
                let nextRepMatchPrice = withLiteral + price1(probabilities[Self.isMatchBase + state2 * 16 + nextState])
                    + price1(probabilities[Self.isRepBase + state2])
                let offset = current + test + 1 + test2
                extendEnd(&end, to: offset)
                let candidate = nextRepMatchPrice + repPrice(0, test2, state2, nextState)
                if candidate < nodePrice[offset] {
                    setNode(offset, price: candidate, previous: current + test + 1, back: 0, previousIsLiteral: true)
                    nodePreviousTwo[offset] = true
                    nodePositionBeforeTwo[offset] = current
                    nodeBackBeforeTwo[offset] = index
                }
            }
        }

        if newLength > available {
            newLength = available
            count = 0
            while newLength > finder.matchLengths[count] { count += 1 }
            finder.matchLengths[count] = newLength
            count += 1
        }
        if newLength >= startLength {
            let normalMatchPrice = matchPrice + price0(probabilities[Self.isRepBase + state])
            extendEnd(&end, to: current + newLength)
            var index = 0
            while startLength > finder.matchLengths[index] { index += 1 }
            var test = startLength
            while true {
                let distance = finder.matchDistances[index]
                var total = normalMatchPrice + distanceLengthPrice(distance, test, positionState)
                if total < nodePrice[current + test] {
                    setNode(current + test, price: total, previous: current, back: distance + Self.reps,
                            previousIsLiteral: false)
                }
                if test == finder.matchLengths[index] {
                    let back = buffer - distance - 1
                    var test2 = test + 1
                    let limit = min(availableFull, test2 + nice)
                    if test2 < limit { test2 = finder.matchLength(buffer, back, from: test2, limit: limit) }
                    test2 -= test + 1
                    if test2 >= 2 {
                        var state2 = Self.afterMatch(state)
                        var nextState = (position + test) & 3
                        let withLiteral = total + price0(probabilities[Self.isMatchBase + state2 * 16 + nextState])
                            + literalPrice(previous: data[buffer + test - 1], matchMode: true,
                                           matchByte: data[back + test], byte: data[buffer + test])
                        state2 = Self.afterLiteral(state2)
                        nextState = (nextState + 1) & 3
                        let nextRepMatchPrice = withLiteral
                            + price1(probabilities[Self.isMatchBase + state2 * 16 + nextState])
                            + price1(probabilities[Self.isRepBase + state2])
                        let offset = current + test + 1 + test2
                        extendEnd(&end, to: offset)
                        total = nextRepMatchPrice + repPrice(0, test2, state2, nextState)
                        if total < nodePrice[offset] {
                            setNode(offset, price: total, previous: current + test + 1, back: 0, previousIsLiteral: true)
                            nodePreviousTwo[offset] = true
                            nodePositionBeforeTwo[offset] = current
                            nodeBackBeforeTwo[offset] = distance + Self.reps
                        }
                    }
                    index += 1
                    if index == count { break }
                }
                test += 1
            }
        }
        return end
    }

    /// `backward`: reverses the chosen path; returns its first step.
    private func backward(_ start: Int) -> (back: Int, length: Int) {
        var current = start
        optimumEnd = current
        var previousMemory = nodePrevious[current]
        var backMemory = nodeBack[current]
        repeat {
            if nodePreviousIsLiteral[current] {
                nodeBack[previousMemory] = Self.literalBack
                nodePreviousIsLiteral[previousMemory] = false
                nodePrevious[previousMemory] = previousMemory - 1
                if nodePreviousTwo[current] {
                    nodePreviousIsLiteral[previousMemory - 1] = false
                    nodePrevious[previousMemory - 1] = nodePositionBeforeTwo[current]
                    nodeBack[previousMemory - 1] = nodeBackBeforeTwo[current]
                }
            }
            let previous = previousMemory
            let backCurrent = backMemory
            backMemory = nodeBack[previous]
            previousMemory = nodePrevious[previous]
            nodeBack[previous] = backCurrent
            nodePrevious[previous] = current
            current = previous
        } while current != 0
        optimumCurrent = nodePrevious[0]
        return (nodeBack[0], nodePrevious[0])
    }
}
