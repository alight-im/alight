/// The platform's LZVN stream encoder (`compression_stream` with
/// `COMPRESSION_LZVN`, `_lzvnStreamEncode`), call for call; 0x900 hashes
/// 14 bits, 0x901 11 bits.
///
/// The stream starts with the four no-op bytes `0e 16 16 0e`. Input is
/// copied into a 256 KiB window and encoded incrementally by `LZVNMatcher`, the
/// matcher `LZVNEncoder` uses, whose state (pending match, previous distance,
/// hash table) carries across calls: each pass visits the positions up to
/// 400 bytes before the window's end (8 once FINALIZE has been seen and
/// all input taken), and match extension stops 4 bytes short of the bytes
/// gathered so far, so output depends on how the input arrives. FINALIZE
/// is remembered for later calls. Encoding writes into a 256 KiB output
/// buffer; a write that does not fit before its end stops the pass at the
/// current position, to be retried. Once the last position is visited, the
/// pending match, the remaining literals (all or nothing) and the 8-byte
/// end marker follow, as room allows.
///
/// Each call loops: take input, compact the output buffer when its drained
/// part reaches 128 KiB, encode, drain output, and once the window holds
/// 128 KiB with the scan past 128 KiB, slide it so the scan sits 64 KiB in
/// (every recorded position moves with it and is raised to 0 before the
/// next pass); it repeats while the iteration consumed or produced bytes.
/// A stream of fewer than 4 bytes is an error once finalized.
final class LZVNStreamEncoder {
    enum Result {
        case ok
        case end
        case error
    }

    private static let inputCapacity = 0x40000
    private static let outputCapacity = 0x40000
    private static let lookahead = 400

    private let input: UnsafeMutablePointer<UInt8>
    private let output: UnsafeMutablePointer<UInt8>
    private let matcher: LZVNMatcher

    private var sourceEnd = 0
    private var current = 0
    private var drainStart = 0

    private var isInitialized = false
    private var isFinalizing = false
    private var isInputComplete = false
    private var isEncodingComplete = false
    private var isEndWritten = false
    private var isDrained = false

    /// An encoder for algorithm 0x900 (LZVN) or 0x901 (its small-table variant).
    init(algorithm: Int) {
        input = .allocate(capacity: Self.inputCapacity + 16)
        input.initialize(repeating: 0, count: Self.inputCapacity + 16)
        output = .allocate(capacity: Self.outputCapacity + 16)
        output.initialize(repeating: 0, count: Self.outputCapacity + 16)
        output[0] = 0x0e
        output[1] = 0x16
        output[2] = 0x16
        output[3] = 0x0e
        matcher = LZVNMatcher(
            hashBits: algorithm == 0x901 ? 11 : 14, output: output, outputEnd: 4, outputLimit: Self.outputCapacity)
        matcher.positions.update(repeating: 0, count: 4 << matcher.hashBits)
        matcher.values.update(repeating: 0, count: 4 << matcher.hashBits)
    }

    deinit {
        input.deallocate()
        output.deallocate()
    }

    /// Encodes from `nextIn` into `nextOut`, advancing both and reducing the
    /// available counts by what was consumed and produced.
    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>,
        finalize: Bool
    ) -> Result {
        if finalize { isFinalizing = true }
        while true {
            var taken = 0
            if !isInputComplete {
                taken = min(availableIn, Self.inputCapacity - sourceEnd)
                if taken > 0 {
                    (input + sourceEnd).update(from: nextIn, count: taken)
                    sourceEnd += taken
                    nextIn += taken
                    availableIn -= taken
                }
                if availableIn == 0, isFinalizing { isInputComplete = true }
            }
            if drainStart >= 0x20000 {
                let count = matcher.outputEnd - drainStart
                output.update(from: output + drainStart, count: count)
                matcher.outputEnd = count
                drainStart = 0
            }

            var flushes = isEncodingComplete
            if !isEncodingComplete {
                if isInitialized {
                    let positions = matcher.positions
                    for index in 0..<(4 << matcher.hashBits) where positions[index] < 0 { positions[index] = 0 }
                } else {
                    guard sourceEnd > 3 else { return isInputComplete ? .error : .ok }
                    matcher.reset(first: UInt32(littleEndian: UnsafeRawPointer(input).loadUnaligned(as: UInt32.self)))
                    isInitialized = true
                }
                let scanEnd = sourceEnd - (isInputComplete ? 8 : Self.lookahead)
                _ = matcher.scan(UnsafePointer(input), current: &current, scanEnd: scanEnd, sourceEnd: sourceEnd)
                if isInputComplete, current >= sourceEnd - 8 { isEncodingComplete = true }
                flushes = isEncodingComplete
            }
            if flushes, !isEndWritten { flush() }

            var drained = 0
            if isDrained {
                if isEndWritten { return .end }
            } else {
                drained = min(availableOut, matcher.outputEnd - drainStart)
                if drained > 0 {
                    nextOut.update(from: output + drainStart, count: drained)
                    drainStart += drained
                    nextOut += drained
                    availableOut -= drained
                }
                if isEndWritten, drainStart == matcher.outputEnd {
                    isDrained = true
                    return .end
                }
            }

            slideWindow()
            if taken == 0, drained == 0 { return isEndWritten && isDrained ? .end : .ok }
        }
    }

    /// Moves the window down so the scan position lands 64 KiB in, once
    /// the window holds 128 KiB and the scan has passed 128 KiB.
    private func slideWindow() {
        guard sourceEnd >= 0x20000, current >= 0x20000 else { return }
        let shift = current - 0x10000
        sourceEnd -= shift
        current -= shift
        matcher.literalStart -= shift
        if var held = matcher.pending {
            held.start -= shift
            held.end -= shift
            matcher.pending = held
        }
        let delta = Int32(truncatingIfNeeded: shift)
        let positions = matcher.positions
        for index in 0..<(4 << matcher.hashBits) { positions[index] &-= delta }
        input.update(from: input + shift, count: sourceEnd)
    }

    /// The end of the stream: the pending match, then every remaining
    /// literal (all or nothing), then the end marker, each only when the
    /// previous step is done and the bytes fit.
    private func flush() {
        if let held = matcher.pending {
            guard matcher.emit(held, UnsafePointer(input)) else { return }
            matcher.pending = nil
        }
        _ = matcher.appendFinalLiterals(UnsafePointer(input), sourceEnd: sourceEnd)
        guard sourceEnd == matcher.literalStart, matcher.outputEnd + 8 <= Self.outputCapacity else { return }
        matcher.appendEndMarker()
        isEndWritten = true
    }
}
