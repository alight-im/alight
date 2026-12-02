/// liblzma 5.4.3's LZMA1 decoder (`lzma_decoder.c`), reproducing exactly how much input it takes
/// and how much output it makes on every call.
///
/// liblzma decodes bit by bit and normalizes the range coder lazily, before each bit, so it takes
/// an input byte only when the next bit needs one. When it runs out mid-symbol it saves its place
/// and has consumed every byte it was given. This port decodes a whole symbol at a time instead.
/// When the input might run out (fewer than 64 bytes left, where one symbol needs at most 50),
/// it logs every probability update. If the input does run out, it undoes the updates and stashes
/// the bytes it was given as consumed. The next call replays the symbol from the stash, so the
/// bytes taken per call are the same.
///
/// Replaying matches liblzma's resumption except for one per-call variable, `eopm_is_valid`. A
/// symbol resumed past its `is_match` bit does not re-run the end-of-payload-marker check that
/// sets it. A symbol resumed at the end-of-payload marker's final normalization skips the check
/// that reads it. `ResumePoint` records which case applies.
final class LZMA1Decoder: LZMADictionaryCoder {
    private static let literalBase = 0
    private static let isMatchBase = literalBase + 0x300 * 16
    private static let isRepBase = isMatchBase + 12 * 16
    private static let isRep0Base = isRepBase + 12
    private static let isRep1Base = isRep0Base + 12
    private static let isRep2Base = isRep1Base + 12
    private static let isRep0LongBase = isRep2Base + 12
    private static let distanceSlotBase = isRep0LongBase + 12 * 16
    private static let distanceSpecialBase = distanceSlotBase + 4 * 64
    private static let alignBase = distanceSpecialBase + 114
    private static let matchLengthBase = alignBase + 16
    private static let repeatLengthBase = matchLengthBase + 514
    private static let probabilityCount = repeatLengthBase + 514

    /// The state that follows a literal (`next_state` in `lzma_decode`).
    private static let stateAfterLiteral = [0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 4, 5]

    /// Where an interrupted symbol stopped in liblzma's state machine.
    private enum ResumePoint {
        /// `SEQ_NORMALIZE` or `SEQ_IS_MATCH`: the end-of-payload-marker check runs again.
        case symbolStart
        /// Any later bit: the check that sets `eopm_is_valid` is skipped.
        case afterIsMatch
        /// `SEQ_EOPM`: the check that reads `eopm_is_valid` is skipped too.
        case endMarker
    }

    /// A decoded symbol's write that the dictionary limit held back (`SEQ_LITERAL_WRITE`,
    /// `SEQ_SHORTREP`, `SEQ_COPY`).
    private enum PendingWrite {
        case literal(UInt8)
        case shortRepeat
        case copy(Int)
    }

    private enum SymbolOutcome {
        case literal(UInt8)
        case shortRepeat
        case match(Int)
        case streamEnd
        case error
    }

    /// The match state a symbol updates, committed only once the symbol completes.
    private struct MatchState {
        var state = 0
        var rep0: UInt32 = 0
        var rep1: UInt32 = 0
        var rep2: UInt32 = 0
        var rep3: UInt32 = 0
    }

    private let probabilities = UnsafeMutablePointer<UInt16>.allocate(capacity: probabilityCount)
    private let undoIndices = UnsafeMutablePointer<Int32>.allocate(capacity: 64)
    private let undoValues = UnsafeMutablePointer<UInt16>.allocate(capacity: 64)
    /// Bytes an interrupted symbol consumed, followed by room for the next call's bytes.
    private let stash = UnsafeMutablePointer<UInt8>.allocate(capacity: 128)
    private var stashCount = 0

    private var range: UInt32 = .max
    private var code: UInt32 = 0
    private var initBytesLeft = 5
    private var match = MatchState()
    private var positionMask = 0
    private var literalContextBits = 0
    private var literalPositionMask = 0
    /// The bytes left to decode, or `UInt64.max` when unknown (`LZMA_VLI_UNKNOWN`).
    private(set) var uncompressedSize = UInt64.max
    private var allowsEndMarker = true
    private var pendingWrite: PendingWrite?
    private var resumePoint: ResumePoint?
    /// How far the symbol being decoded has got, recorded as `resumePoint` if input runs out.
    private var progress = ResumePoint.symbolStart

    deinit {
        probabilities.deallocate()
        undoIndices.deallocate()
        undoValues.deallocate()
        stash.deallocate()
    }

    /// Resets the coder for new literal and position parameters (`lzma_decoder_reset`).
    func reset(lc: Int, lp: Int, pb: Int) {
        positionMask = (1 << pb) - 1
        literalContextBits = lc
        literalPositionMask = (1 << lp) - 1
        probabilities.initialize(repeating: 1024, count: Self.probabilityCount)
        match = MatchState()
        range = .max
        code = 0
        initBytesLeft = 5
        pendingWrite = nil
        resumePoint = nil
        stashCount = 0
    }

    /// Sets the size of the data that follows (`lzma_decoder_uncompressed`).
    func setUncompressedSize(_ size: UInt64, allowsEndMarker: Bool) {
        uncompressedSize = size
        self.allowsEndMarker = allowsEndMarker
    }

    func decode(
        _ dictionary: inout LZMADictionary, _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int
    ) -> LZMACoderStatus {
        while initBytesLeft > 0 {
            guard inPosition < inSize else { return .ok }
            if initBytesLeft == 5, input[inPosition] != 0 { return .error }
            code = code << 8 | UInt32(input[inPosition])
            inPosition += 1
            initBytesLeft -= 1
        }

        let dictionaryStart = dictionary.position
        let callerLimit = dictionary.limit
        var mightFinishWithoutEndMarker = false
        if uncompressedSize != .max, uncompressedSize <= UInt64(dictionary.limit - dictionary.position) {
            dictionary.limit = dictionary.position + Int(uncompressedSize)
            mightFinishWithoutEndMarker = true
        }

        var status = LZMACoderStatus.ok
        decoding: while true {
            if let pending = pendingWrite {
                switch pending {
                case .literal(let byte):
                    if dictionary.put(byte) { break decoding }
                case .shortRepeat:
                    if dictionary.put(dictionary.byte(atDistance: Int(match.rep0))) { break decoding }
                case .copy(var length):
                    if dictionary.repeatMatch(distance: Int(match.rep0), length: &length) {
                        pendingWrite = .copy(length)
                        break decoding
                    }
                }
                pendingWrite = nil
            }
            guard let outcome = decodeSymbol(dictionary, mightFinishWithoutEndMarker, input, &inPosition, inSize)
            else { break decoding }
            switch outcome {
            case .literal(let byte): pendingWrite = .literal(byte)
            case .shortRepeat: pendingWrite = .shortRepeat
            case .match(let length): pendingWrite = .copy(length)
            case .streamEnd:
                status = .streamEnd
                break decoding
            case .error:
                status = .error
                break decoding
            }
        }

        dictionary.limit = callerLimit
        if uncompressedSize != .max {
            uncompressedSize -= UInt64(dictionary.position - dictionaryStart)
            if uncompressedSize == 0, status == .ok, pendingWrite != nil { status = .error }
        }
        if status == .streamEnd {
            range = .max
            code = 0
            initBytesLeft = 5
            pendingWrite = nil
        }
        return status
    }

    /// Decodes the next symbol, or returns `nil` with the input consumed when it runs out first.
    private func decodeSymbol(
        _ dictionary: LZMADictionary, _ mightFinish: Bool,
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int
    ) -> SymbolOutcome? {
        let available = inSize - inPosition
        if stashCount == 0, available >= 64 {
            var cursor = LZMARangeCursor(
                range: range, code: code, input: input.advanced(by: inPosition), count: available,
                probabilities: probabilities, undoIndices: nil, undoValues: nil)
            var state = match
            do throws(LZMAInputExhausted) {
                let outcome = try decodeSymbol(&cursor, &state, dictionary, mightFinish)
                commit(cursor, state)
                inPosition += cursor.position
                return outcome
            } catch {
                preconditionFailure("an LZMA symbol takes at most 50 input bytes")
            }
        }

        let taken = Swift.min(available, 64)
        if taken > 0 {
            stash.advanced(by: stashCount).update(from: input.advanced(by: inPosition), count: taken)
        }
        var cursor = LZMARangeCursor(
            range: range, code: code, input: stash, count: stashCount + taken,
            probabilities: probabilities, undoIndices: undoIndices, undoValues: undoValues)
        var state = match
        do throws(LZMAInputExhausted) {
            let outcome = try decodeSymbol(&cursor, &state, dictionary, mightFinish)
            commit(cursor, state)
            inPosition += Swift.max(0, cursor.position - stashCount)
            stashCount = 0
            return outcome
        } catch {
            for index in stride(from: cursor.undoCount - 1, through: 0, by: -1) {
                probabilities[Int(undoIndices[index])] = undoValues[index]
            }
            stashCount += taken
            inPosition += taken
            resumePoint = progress
            return nil
        }
    }

    private func commit(_ cursor: LZMARangeCursor, _ state: MatchState) {
        range = cursor.range
        code = cursor.code
        match = state
        resumePoint = nil
    }

    private func decodeSymbol(
        _ cursor: inout LZMARangeCursor, _ match: inout MatchState, _ dictionary: LZMADictionary, _ mightFinish: Bool
    ) throws(LZMAInputExhausted) -> SymbolOutcome {
        let resumedFrom = resumePoint
        progress = .symbolStart
        var endMarkerIsValid = uncompressedSize == .max
        let positionState = dictionary.position & positionMask

        if mightFinish, dictionary.position == dictionary.limit {
            try cursor.normalize()
            if cursor.code == 0 { return .streamEnd }
            if !allowsEndMarker { return .error }
            if resumedFrom == nil || resumedFrom == .symbolStart { endMarkerIsValid = true }
        }

        if try cursor.bit(Self.isMatchBase + match.state * 16 + positionState) == 0 {
            progress = .afterIsMatch
            let previous = Int(dictionary.byte(atDistance: 0))
            let literalIndex =
                ((dictionary.position & literalPositionMask) << literalContextBits)
                + (previous >> (8 - literalContextBits))
            let base = Self.literalBase + 0x300 * literalIndex
            var symbol = 1
            if match.state < 7 {
                while symbol < 0x100 {
                    symbol = symbol << 1 | Int(try cursor.bit(base + symbol))
                }
            } else {
                var matchByte = Int(dictionary.byte(atDistance: Int(match.rep0))) << 1
                var offset = 0x100
                while symbol < 0x100 {
                    let matchBit = matchByte & offset
                    let bit = try cursor.bit(base + offset + matchBit + symbol)
                    symbol = symbol << 1 | Int(bit)
                    offset &= bit == 0 ? ~matchBit : matchBit
                    matchByte <<= 1
                }
            }
            match.state = Self.stateAfterLiteral[match.state]
            return .literal(UInt8(truncatingIfNeeded: symbol))
        }
        progress = .afterIsMatch

        if try cursor.bit(Self.isRepBase + match.state) == 0 {
            match.state = match.state < 7 ? 7 : 10
            match.rep3 = match.rep2
            match.rep2 = match.rep1
            match.rep1 = match.rep0
            let length = try decodeLength(&cursor, Self.matchLengthBase, positionState)
            let slotBase = Self.distanceSlotBase + 64 * Swift.min(length - 2, 3)
            var slot = 1
            while slot < 64 {
                slot = slot << 1 | Int(try cursor.bit(slotBase + slot))
            }
            slot -= 64
            if slot < 4 {
                match.rep0 = UInt32(slot)
            } else {
                let bitCount = (slot >> 1) - 1
                match.rep0 = UInt32(2 | (slot & 1))
                if slot < 14 {
                    match.rep0 <<= UInt32(bitCount)
                    let base = Self.distanceSpecialBase + Int(match.rep0) - slot - 1
                    var symbol = 1
                    for offset in 0..<bitCount {
                        let bit = try cursor.bit(base + symbol)
                        symbol = symbol << 1 | Int(bit)
                        if bit == 1 { match.rep0 &+= 1 << UInt32(offset) }
                    }
                } else {
                    for _ in 0..<(bitCount - 4) {
                        match.rep0 = match.rep0 << 1 &+ (try cursor.directBit())
                    }
                    match.rep0 <<= 4
                    var symbol = 1
                    for offset in 0..<4 {
                        let bit = try cursor.bit(Self.alignBase + symbol)
                        symbol = symbol << 1 | Int(bit)
                        if bit == 1 { match.rep0 &+= 1 << UInt32(offset) }
                    }
                    if match.rep0 == .max {
                        if resumedFrom != .endMarker, !endMarkerIsValid { return .error }
                        progress = .endMarker
                        try cursor.normalize()
                        return cursor.code == 0 ? .streamEnd : .error
                    }
                }
            }
            guard dictionary.full > Int(match.rep0) else { return .error }
            return .match(length)
        }

        guard dictionary.full > 0 else { return .error }
        if try cursor.bit(Self.isRep0Base + match.state) == 0 {
            if try cursor.bit(Self.isRep0LongBase + match.state * 16 + positionState) == 0 {
                match.state = match.state < 7 ? 9 : 11
                return .shortRepeat
            }
        } else if try cursor.bit(Self.isRep1Base + match.state) == 0 {
            swap(&match.rep0, &match.rep1)
        } else if try cursor.bit(Self.isRep2Base + match.state) == 0 {
            (match.rep0, match.rep1, match.rep2) = (match.rep2, match.rep0, match.rep1)
        } else {
            (match.rep0, match.rep1, match.rep2, match.rep3) = (match.rep3, match.rep0, match.rep1, match.rep2)
        }
        match.state = match.state < 7 ? 8 : 11
        return .match(try decodeLength(&cursor, Self.repeatLengthBase, positionState))
    }

    /// Decodes a match length (`len_decode`): choice bits, then a 3-, 3- or 8-bit tree.
    private func decodeLength(
        _ cursor: inout LZMARangeCursor, _ base: Int, _ positionState: Int
    ) throws(LZMAInputExhausted) -> Int {
        if try cursor.bit(base) == 0 {
            return try cursor.bitTree(base + 2 + positionState * 8, bitCount: 3) - 8 + 2
        }
        if try cursor.bit(base + 1) == 0 {
            return try cursor.bitTree(base + 2 + 128 + positionState * 8, bitCount: 3) - 8 + 2 + 8
        }
        return try cursor.bitTree(base + 2 + 256, bitCount: 8) - 256 + 2 + 16
    }
}

/// Thrown when a symbol needs an input byte that has not arrived yet.
struct LZMAInputExhausted: Error {}

/// The range decoder (`range_decoder.h`) reading one symbol's bits, with an optional undo log
/// of the probabilities it adapts.
struct LZMARangeCursor {
    var range: UInt32
    var code: UInt32
    let input: UnsafePointer<UInt8>
    let count: Int
    let probabilities: UnsafeMutablePointer<UInt16>
    let undoIndices: UnsafeMutablePointer<Int32>?
    let undoValues: UnsafeMutablePointer<UInt16>?
    var position = 0
    var undoCount = 0

    init(
        range: UInt32, code: UInt32, input: UnsafePointer<UInt8>, count: Int,
        probabilities: UnsafeMutablePointer<UInt16>, undoIndices: UnsafeMutablePointer<Int32>?,
        undoValues: UnsafeMutablePointer<UInt16>?
    ) {
        self.range = range
        self.code = code
        self.input = input
        self.count = count
        self.probabilities = probabilities
        self.undoIndices = undoIndices
        self.undoValues = undoValues
    }

    /// `rc_normalize`: takes one byte when the range has dropped below 2^24.
    @inline(__always)
    mutating func normalize() throws(LZMAInputExhausted) {
        guard range < 1 << 24 else { return }
        guard position < count else { throw LZMAInputExhausted() }
        range <<= 8
        code = code << 8 | UInt32(input[position])
        position += 1
    }

    @inline(__always)
    mutating func bit(_ index: Int) throws(LZMAInputExhausted) -> UInt32 {
        try normalize()
        let probability = probabilities[index]
        if let undoIndices, let undoValues {
            undoIndices[undoCount] = Int32(index)
            undoValues[undoCount] = probability
            undoCount += 1
        }
        let bound = (range >> 11) &* UInt32(probability)
        if code < bound {
            range = bound
            probabilities[index] = probability &+ ((2048 &- probability) >> 5)
            return 0
        }
        range &-= bound
        code &-= bound
        probabilities[index] = probability &- (probability >> 5)
        return 1
    }

    /// `rc_direct`: one bit with a fixed probability of one half.
    @inline(__always)
    mutating func directBit() throws(LZMAInputExhausted) -> UInt32 {
        try normalize()
        range >>= 1
        code &-= range
        let mask = 0 &- (code >> 31)
        code &+= range & mask
        return mask &+ 1
    }

    /// Decodes `bitCount` bits most-significant first; returns the symbol with its leading 1.
    @inline(__always)
    mutating func bitTree(_ base: Int, bitCount: Int) throws(LZMAInputExhausted) -> Int {
        var symbol = 1
        for _ in 0..<bitCount {
            symbol = symbol << 1 | Int(try bit(base + symbol))
        }
        return symbol
    }
}
