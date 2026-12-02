/// The platform's LZFSE stream encoder (`compression_stream` encode for
/// 0x801, 0x802 and 0x891), call for call.
///
/// Input is copied into a 0xC0000-byte window and output is produced into
/// a 0xC0000-byte buffer that each call drains into the caller's buffer.
/// Every call loops over four steps until one pass neither takes input nor
/// gives output:
///
/// 1. Take as much input as the window holds. Once the caller's input is
///    empty on a finalizing call, the input has ended.
/// 2. Once the drained part of the output buffer reaches 0x60000 bytes, move
///    the undrained bytes to its start.
/// 3. Encode. Before the input ends, nothing happens until 4096 bytes are
///    buffered; from then on the match search (`LZFSEStreamMatcher`) runs up to 400
///    bytes short of the buffered end, so the result depends on how the
///    input arrives. When the input ends under 4096 bytes without the
///    search having started, the whole input becomes one LZVN block
///    (`bvxn`, 14-bit hash for every variant) when that is smaller, else one
///    stored block (`bvx-`), each followed by `bvx$`. Otherwise the search
///    runs up to 8 bytes short of the end; once it gets there, the pending
///    match, the last literals, the last block and `bvx$` are written
///    (retried on later calls while the output buffer lacks room).
/// 4. Give out what the output buffer holds; when everything is written and
///    given out, the stream ends. Then, with at least 0x60000 bytes buffered
///    and the search past 0x80000, the window slides so the search position
///    becomes 0x40000.
///
/// A block that does not fit in the output buffer stops the search where it
/// is; it resumes there once the caller has drained enough.
final class LZFSEStreamEncoder {
    enum Result {
        case ok
        case end
        case error
    }

    private static let windowCapacity = 0xc0000
    private static let outputCapacity = 0xc0000
    private static let compactionThreshold = 0x60000
    private static let slideThreshold = 0x60000
    private static let slideStart = 0x80000
    private static let slideKeep = 0x40000
    private static let smallInputLimit = 0x1000
    private static let lzvnHashBits = 14

    private let parameters: LZFSEEncoder.Parameters
    private let window: UnsafeMutableBufferPointer<UInt8>
    private var output: LZFSEStreamOutputBuffer
    private var windowEnd = 0
    private var matcher: LZFSEStreamMatcher?
    private var isFinalizing = false
    private var inputEnded = false
    private var inputEncoded = false
    private var streamWritten = false
    private var streamEnded = false

    /// An encoder for 0x801, 0x802 or 0x891; nil for other algorithms.
    init?(algorithm: UInt32) {
        guard let parameters = LZFSEEncoder.Parameters(algorithm: algorithm) else { return nil }
        self.parameters = parameters
        window = .allocate(capacity: Self.windowCapacity)
        window.initialize(repeating: 0)
        output = LZFSEStreamOutputBuffer(storage: .allocate(capacity: Self.outputCapacity))
        output.storage.initialize(repeating: 0)
    }

    deinit {
        window.deallocate()
        output.storage.deallocate()
    }

    /// One `compression_stream_process` call: takes input from `nextIn`,
    /// writes output to `nextOut`, and advances both.
    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>, finalize: Bool
    ) -> Result {
        if finalize { isFinalizing = true }
        while true {
            let taken = takeInput(availableIn: &availableIn, nextIn: &nextIn)
            output.compactIfDrained(past: Self.compactionThreshold)
            encode()
            if streamEnded { return .end }
            let given = output.drain(availableOut: &availableOut, nextOut: &nextOut)
            if streamWritten, output.isDrained {
                streamEnded = true
                return .end
            }
            slideWindow()
            if taken == 0, given == 0 { return .ok }
        }
    }

    /// Copies input into the window; returns the bytes taken.
    private func takeInput(availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>) -> Int {
        guard !inputEnded else { return 0 }
        let count = max(0, min(availableIn, Self.windowCapacity - windowEnd))
        if count > 0, let base = window.baseAddress {
            (base + windowEnd).update(from: nextIn, count: count)
            windowEnd += count
            nextIn += count
            availableIn -= count
        }
        if availableIn <= 0, isFinalizing { inputEnded = true }
        return count
    }

    private func encode() {
        var search: Bool
        if inputEnded {
            search = !inputEncoded && (matcher != nil || windowEnd >= Self.smallInputLimit)
            if !inputEncoded, !search { search = !encodeSmallInput() }
        } else {
            search = matcher != nil || windowEnd >= Self.smallInputLimit
        }
        // The matcher is mutated in place through optional chaining: copying
        // it out would copy its hash table on every call.
        if search {
            if matcher == nil { matcher = LZFSEStreamMatcher(parameters: parameters) }
            let limit = windowEnd - (inputEnded ? 8 : 400)
            matcher?.search(source: UnsafeBufferPointer(window), sourceEnd: windowEnd, to: limit, into: &output)
            if inputEnded, let position = matcher?.position, position >= windowEnd - 8 { inputEncoded = true }
        }
        if inputEncoded, !streamWritten,
           let written = matcher?.finish(source: UnsafeBufferPointer(window), sourceEnd: windowEnd, into: &output) {
            streamWritten = written
        }
    }

    /// Codes a whole input under 4096 bytes as one LZVN or stored block;
    /// false when neither fits, leaving it to the match search.
    private func encodeSmallInput() -> Bool {
        let count = windowEnd
        let room = output.room
        guard room > 16 else { return false }
        let source = UnsafeBufferPointer(rebasing: window[0..<count])
        let payloadStart = output.end + 12
        let payload = LZVNEncoder.encode(
            source, into: UnsafeMutableBufferPointer(rebasing: output.storage[payloadStart..<(payloadStart + room - 16)]),
            hashBits: Self.lzvnHashBits)
        if payload != 0, payload < count {
            output.write(Array("bvxn".utf8) + littleEndian32(count) + littleEndian32(payload), at: output.end)
            output.write(Array("bvx$".utf8), at: payloadStart + payload)
            output.end += payload + 16
        } else if room >= count + 12 {
            output.write(Array("bvx-".utf8) + littleEndian32(count), at: output.end)
            output.write(Array(source), at: output.end + 8)
            output.write(Array("bvx$".utf8), at: output.end + 8 + count)
            output.end += count + 12
        } else {
            return false
        }
        inputEncoded = true
        streamWritten = true
        return true
    }

    /// Slides the window so the search position becomes 0x40000, once
    /// 0x60000 bytes are buffered and the search is past 0x80000.
    private func slideWindow() {
        guard windowEnd >= Self.slideThreshold, let position = matcher?.position, position > Self.slideStart
        else { return }
        let delta = position - Self.slideKeep
        matcher?.translate(by: delta)
        windowEnd -= delta
        if windowEnd > 0, let base = window.baseAddress {
            base.update(from: base + delta, count: windowEnd)
        }
    }

    private func littleEndian32(_ value: Int) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}

/// The encoder's output buffer: bytes `start..<end` are written and not yet
/// given to the caller.
private struct LZFSEStreamOutputBuffer {
    let storage: UnsafeMutableBufferPointer<UInt8>
    var start = 0
    var end = 0

    var room: Int { storage.count - end }
    var isDrained: Bool { start == end }

    mutating func write(_ bytes: [UInt8], at offset: Int) {
        guard offset >= 0, offset + bytes.count <= storage.count else { return }
        _ = UnsafeMutableBufferPointer(rebasing: storage[offset..<(offset + bytes.count)]).update(fromContentsOf: bytes)
    }

    mutating func append(_ bytes: [UInt8]) -> Bool {
        guard bytes.count <= room else { return false }
        write(bytes, at: end)
        end += bytes.count
        return true
    }

    mutating func compactIfDrained(past threshold: Int) {
        guard start >= threshold, let base = storage.baseAddress else { return }
        let pending = end - start
        if pending > 0 { base.update(from: base + start, count: pending) }
        start = 0
        end = pending
    }

    /// Copies as much as fits into the caller's buffer; returns the count.
    mutating func drain(availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>) -> Int {
        let count = max(0, min(availableOut, end - start))
        if count > 0, let base = storage.baseAddress {
            nextOut.update(from: base + start, count: count)
            start += count
            nextOut += count
            availableOut -= count
        }
        return count
    }
}

/// The resumable LZFSE match search and block collector, the same search
/// as `LZFSEMatchEncoder` (see there) run in pieces over a sliding window:
/// `search` visits positions up to a limit and stops early, keeping its
/// place, when a block does not fit in the output; `translate` moves every
/// position when the window slides.
private struct LZFSEStreamMatcher {
    private static let maxDistance = 262_139
    private static let unsetPosition = Int32(-4 * 262_139)
    private static let maxMatchLength = 235_900
    private static let goodMatchLength = 40
    private static let literalLag = 946
    private static let maxLiteralRun = 315
    private static let maxMatchPiece = 2359

    private struct Match {
        var start = 0
        var reference = 0
        var length = 0
    }

    private let parameters: LZFSEEncoder.Parameters
    private var positions: [Int32]
    private var values: [UInt32]
    /// The next position to visit (`src_encode_i`).
    private(set) var position = 0
    private var literalStart = 0
    private var pending = Match()
    private var literals: [UInt8] = []
    private var literalLengths: [Int] = []
    private var matchLengths: [Int] = []
    private var distances: [Int] = []
    /// The output room at which the current block last failed to fit. The
    /// block coder's room checks are monotone, so while the block is
    /// unchanged a retry with no more room is skipped (Apple re-codes it).
    private var failedRoom: Int?

    init(parameters: LZFSEEncoder.Parameters) {
        self.parameters = parameters
        positions = [Int32](repeating: Self.unsetPosition, count: 4 << parameters.hashBits)
        values = [UInt32](repeating: 0, count: 4 << parameters.hashBits)
    }

    /// Visits positions up to (not including) `limit`.
    mutating func search(
        source: UnsafeBufferPointer<UInt8>, sourceEnd: Int, to limit: Int, into output: inout LZFSEStreamOutputBuffer
    ) {
        let raw = UnsafeRawBufferPointer(source)
        func load32(_ offset: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        func load64(_ offset: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
        let shift = UInt32(32 - parameters.hashBits)
        while position < limit {
            let value = load32(position)
            let bucket = 4 * Int((value &* 0x9e37_79b1) >> shift)
            if position >= literalStart {
                var bestLength = 0
                var bestReference = 0
                for slot in 0..<4 where values[bucket + slot] == value {
                    let reference = Int(positions[bucket + slot])
                    guard reference + Self.maxDistance >= position else { continue }
                    var length = 4
                    let lengthLimit = sourceEnd - position - 8
                    if lengthLimit >= 5 {
                        while true {
                            let difference = load64(reference + length) ^ load64(position + length)
                            if difference != 0 {
                                length += difference.trailingZeroBitCount / 8
                                break
                            }
                            length += 8
                            if length >= lengthLimit { break }
                        }
                    }
                    if length > bestLength {
                        bestLength = length
                        bestReference = reference
                    }
                }
                if bestLength == 0 {
                    if position - literalStart >= Self.literalLag {
                        if pending.length != 0 {
                            guard emit(pending, source: source, into: &output) else { return }
                            pending = Match()
                        } else {
                            let run = Match(
                                start: literalStart + Self.maxLiteralRun,
                                reference: literalStart + Self.maxLiteralRun - 1, length: 0)
                            guard emit(run, source: source, into: &output) else { return }
                        }
                    }
                } else {
                    var start = position
                    var reference = bestReference
                    while start > literalStart, reference > 0, source[reference - 1] == source[start - 1] {
                        start -= 1
                        reference -= 1
                    }
                    let incoming = Match(
                        start: start, reference: reference,
                        length: min(bestLength, Self.maxMatchLength) + position - start)
                    if incoming.length >= Self.goodMatchLength {
                        guard emit(incoming, source: source, into: &output) else { return }
                        pending = Match()
                    } else if pending.length == 0 {
                        pending = incoming
                    } else if pending.start + pending.length <= incoming.start {
                        guard emit(pending, source: source, into: &output) else { return }
                        pending = incoming
                    } else {
                        guard emit(incoming.length > pending.length ? incoming : pending, source: source, into: &output)
                        else { return }
                        pending = Match()
                    }
                }
            }
            for slot in stride(from: 3, to: 0, by: -1) {
                positions[bucket + slot] = positions[bucket + slot - 1]
                values[bucket + slot] = values[bucket + slot - 1]
            }
            positions[bucket] = Int32(truncatingIfNeeded: position)
            values[bucket] = value
            position += 1
        }
    }

    /// Writes the pending match, the last literals, the last block and
    /// `bvx$`; false (to be retried) when the output lacks room.
    mutating func finish(source: UnsafeBufferPointer<UInt8>, sourceEnd: Int, into output: inout LZFSEStreamOutputBuffer) -> Bool {
        if pending.length != 0 {
            guard emit(pending, source: source, into: &output) else { return false }
            pending = Match()
        }
        if sourceEnd > literalStart {
            guard emit(Match(start: sourceEnd, reference: sourceEnd - 1, length: 0), source: source, into: &output)
            else { return false }
        }
        guard codeBlock(into: &output) else { return false }
        return output.append(Array("bvx$".utf8))
    }

    /// Moves every position `delta` bytes back as the window slides;
    /// remembered positions never go below the unset position.
    mutating func translate(by delta: Int) {
        position -= delta
        literalStart -= delta
        pending.start -= delta
        pending.reference -= delta
        let step = Int32(truncatingIfNeeded: delta)
        for index in positions.indices {
            positions[index] = max(positions[index] &- step, Self.unsetPosition)
        }
    }

    private mutating func emit(_ match: Match, source: UnsafeBufferPointer<UInt8>, into output: inout LZFSEStreamOutputBuffer) -> Bool {
        if push(match, source: source) { return true }
        guard codeBlock(into: &output) else { return false }
        return push(match, source: source)
    }

    /// Adds a match (split into pieces as `LZFSEMatchEncoder` does) to the
    /// current block; false, with nothing added, when the block is full.
    private mutating func push(_ match: Match, source: UnsafeBufferPointer<UInt8>) -> Bool {
        let saved = (literalLengths.count, literals.count, literalStart)
        func entry(_ literalCount: Int, _ matchLength: Int, _ distance: Int) -> Bool {
            guard literalLengths.count + 9 <= parameters.matchesPerBlock,
                  literals.count + literalCount + 16 <= parameters.literalsPerBlock,
                  literalStart >= 0, literalStart + literalCount <= source.count
            else { return false }
            literalLengths.append(literalCount)
            matchLengths.append(matchLength)
            distances.append(distance)
            literals += source[literalStart..<(literalStart + literalCount)]
            literalStart += literalCount + matchLength
            failedRoom = nil
            return true
        }
        var literalCount = match.start - literalStart
        var matchLength = match.length
        let distance = match.start - match.reference
        var fits = true
        while fits, literalCount > Self.maxLiteralRun {
            fits = entry(Self.maxLiteralRun, 0, 1)
            literalCount -= Self.maxLiteralRun
        }
        while fits, matchLength > Self.maxMatchPiece {
            fits = entry(literalCount, Self.maxMatchPiece, distance)
            literalCount = 0
            matchLength -= Self.maxMatchPiece
        }
        if fits, literalCount > 0 || matchLength > 0 { fits = entry(literalCount, matchLength, distance) }
        if !fits {
            literalLengths.removeSubrange(saved.0...)
            matchLengths.removeSubrange(saved.0...)
            distances.removeSubrange(saved.0...)
            literals.removeSubrange(saved.1...)
            literalStart = saved.2
        }
        return fits
    }

    /// Codes the collected matches and literals as one `bvx2` block into
    /// the output; false (nothing changed) when it does not fit.
    private mutating func codeBlock(into output: inout LZFSEStreamOutputBuffer) -> Bool {
        guard !literals.isEmpty || !literalLengths.isEmpty else { return true }
        if let failedRoom, output.room <= failedRoom { return false }
        guard let block = LZFSEBlockCoder.code(
            literals: literals, literalLengths: literalLengths, matchLengths: matchLengths,
            distances: distances, room: output.room),
            output.append(block)
        else {
            failedRoom = output.room
            return false
        }
        failedRoom = nil
        literals.removeAll(keepingCapacity: true)
        literalLengths.removeAll(keepingCapacity: true)
        matchLengths.removeAll(keepingCapacity: true)
        distances.removeAll(keepingCapacity: true)
        return true
    }
}
