/// The stream encoder of `COMPRESSION_ZLIB` (0x205), call for call: Apple's
/// `zlib_stream_process` drives the zlib 1.2.5 it embeds
/// (`deflateInit2_(level 5, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY)`) with one
/// `deflate()` per call — `Z_NO_FLUSH` until FINALIZE has been seen once, then
/// `Z_FINISH` on every later call — and ends the stream with `deflateEnd` on
/// `Z_STREAM_END`.
///
/// This class is that `deflate()` as a resumable state machine: the lazy
/// matcher (`deflate_slow`), window filling and sliding, the pending output
/// buffer and its partial draining (`flush_pending`), and the bookkeeping that
/// decides when a call returns early. Blocks are built by `ZlibDeflateTrees`,
/// the same tree code the buffer encoder uses; zlib's 16-bit bit buffer, which
/// decides how many finished bytes are already visible in the pending buffer,
/// is modelled on top of it (see `visibleEnd`).
final class ZlibDeflateStreamEncoder {
    /// The outcome of one call, before the dispatcher's rule that a finalizing
    /// call that moves neither pointer is an error.
    enum Result {
        case ok
        case end
        case error
    }

    /// What `deflate_slow` reports to `deflate()`.
    private enum BlockState {
        case needMore
        case blockDone
        case finishStarted
        case finishDone
    }

    // Level 5 of zlib's configuration table.
    private static let level = 5
    private static let goodLength = 8
    private static let maxLazy = 16
    private static let niceLength = 32
    private static let maxChain = 32

    private static let windowSize = 1 << 15
    private static let windowMask = windowSize - 1
    private static let hashBits = 15
    private static let hashMask = (1 << hashBits) - 1
    private static let hashShift = 5
    private static let minMatch = 3
    private static let maxMatch = 258
    private static let minLookahead = maxMatch + minMatch + 1
    private static let maxDistance = windowSize - minLookahead
    private static let tooFar = 4096
    private static let symbolLimit = (1 << 14) - 1
    private static let windowInit = maxMatch
    /// zlib's `uInt` avail_in / avail_out: the wrapper clamps sizes to it.
    private static let maxAvailable = Int(UInt32.max)

    private var window = [UInt8](repeating: 0, count: 2 * windowSize)
    private var head = [Int](repeating: 0, count: 1 << hashBits)
    private var previous = [Int](repeating: 0, count: windowSize)
    private var highWater = 0
    private var hash = 0
    private var stringStart = 0
    private var blockStart = 0
    private var lookahead = 0
    private var matchStart = 0
    private var matchLength = minMatch - 1
    private var previousLength = minMatch - 1
    private var previousMatch = 0
    private var matchAvailable = false
    private var trees = ZlibDeflateTrees()

    /// `trees.output` holds every completed byte; bytes before
    /// `pendingStart` were already delivered, and `alignedIndex` is where the
    /// stream was last byte aligned (after a stored block or the last block).
    private var pendingStart = 0
    private var alignedIndex = 0

    /// FINALIZE was seen: every later call is `deflate(Z_FINISH)`.
    private var finalizing = false
    /// zlib's FINISH_STATE.
    private var finishing = false
    /// zlib's `last_flush`: -1 after an early return on a full output buffer,
    /// else the previous call's flush (0 none, 4 finish).
    private var lastFlush = 0
    /// `deflateEnd` ran: the state is gone and `deflate()` fails.
    private var ended = false

    // The current call's buffers (zlib's next_in/avail_in, next_out/avail_out).
    private var input: UnsafePointer<UInt8>?
    private var inputAvailable = 0
    private var output: UnsafeMutablePointer<UInt8>?
    private var outputAvailable = 0

    init() {}

    /// One `compression_stream_process` call: consumes input into the
    /// window, writes what output is ready, and advances both buffers.
    func process(availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
                 nextOut: inout UnsafeMutablePointer<UInt8>, finalize: Bool) -> Result {
        if finalize { finalizing = true }
        guard !ended else { return .error }
        let inputGiven = min(max(availableIn, 0), Self.maxAvailable)
        let outputGiven = min(max(availableOut, 0), Self.maxAvailable)
        input = nextIn
        inputAvailable = inputGiven
        output = nextOut
        outputAvailable = outputGiven
        let finished = deflate(finish: finalizing)
        let consumed = inputGiven - inputAvailable
        let produced = outputGiven - outputAvailable
        nextIn += consumed
        availableIn -= consumed
        nextOut += produced
        availableOut -= produced
        input = nil
        output = nil
        guard finished else { return .ok }
        ended = true
        return .end
    }

    // MARK: deflate()

    /// zlib's `deflate()` for a raw stream; true on `Z_STREAM_END`. Its
    /// `Z_BUF_ERROR` returns are successes for the wrapper and return false.
    private func deflate(finish: Bool) -> Bool {
        let flush = finish ? 4 : 0
        if outputAvailable == 0 { return false }
        let oldFlush = lastFlush
        lastFlush = flush
        if pendingCount != 0 {
            flushPending()
            if outputAvailable == 0 {
                lastFlush = -1
                return false
            }
        } else if inputAvailable == 0 && flush <= oldFlush && !finish {
            return false
        }
        if finishing && inputAvailable != 0 { return false }
        if inputAvailable != 0 || lookahead != 0 || (finish && !finishing) {
            let state = deflateSlow(finish: finish)
            if state == .finishStarted || state == .finishDone { finishing = true }
            if state == .needMore || state == .finishStarted {
                if outputAvailable == 0 { lastFlush = -1 }
                return false
            }
            // `block_done` only answers partial, sync and full flushes, which this stream never requests.
        }
        return finish
    }

    // MARK: Pending output

    /// End of the bytes zlib has already moved to its pending buffer. zlib
    /// keeps up to 16 bits in `bi_buf` and writes them two bytes at a time
    /// when a code no longer fits, so `t` bits after the last alignment have
    /// released `2 * ((t - 1) / 16)` bytes, where `trees` released `t / 8`.
    private var visibleEnd: Int {
        let bits = (trees.output.count - alignedIndex) * 8 + trees.pendingBits
        return bits == 0 ? trees.output.count : alignedIndex + 2 * ((bits - 1) / 16)
    }

    private var pendingCount: Int { visibleEnd - pendingStart }

    /// zlib's `flush_pending`: copies what fits, and rewinds the buffer once
    /// it has been delivered entirely.
    private func flushPending() {
        let count = min(pendingCount, outputAvailable)
        guard count > 0, let destination = output else { return }
        trees.output.withUnsafeBufferPointer { bytes in
            guard let base = bytes.baseAddress else { return }
            destination.update(from: base + pendingStart, count: count)
        }
        output = destination + count
        outputAvailable -= count
        pendingStart += count
        if pendingCount == 0 {
            trees.output.removeFirst(pendingStart)
            alignedIndex -= pendingStart
            pendingStart = 0
        }
    }

    /// zlib's FLUSH_BLOCK_ONLY: ends the block at `stringStart` and drains.
    private func flushBlockOnly(last: Bool) {
        let stored: ArraySlice<UInt8>? = blockStart >= 0 ? window[blockStart..<stringStart] : nil
        let countBefore = trees.output.count
        let bitsBefore = trees.pendingBits
        trees.flushBlock(stored: stored, level: Self.level, last: last)
        // A stored block leaves the stream aligned with nothing held back. It is
        // recognisable by its size: a Huffman block is only chosen when it is
        // strictly shorter than the stored one would be.
        if last {
            alignedIndex = trees.output.count
        } else if let stored, trees.pendingBits == 0,
                  trees.output.count == countBefore + (bitsBefore + 3 + 7) / 8 + 4 + stored.count
        {
            alignedIndex = trees.output.count
        }
        blockStart = stringStart
        flushPending()
    }

    // MARK: Window

    private func updateHash(_ byte: UInt8) {
        hash = ((hash << Self.hashShift) ^ Int(byte)) & Self.hashMask
    }

    /// Inserts the string at `position`, returning the previous head.
    private func insertString(_ position: Int) -> Int {
        updateHash(window[position + Self.minMatch - 1])
        let match = head[hash]
        previous[position & Self.windowMask] = match
        head[hash] = position
        return match
    }

    private func slideHash() {
        for index in head.indices { head[index] = head[index] >= Self.windowSize ? head[index] - Self.windowSize : 0 }
        for index in previous.indices {
            previous[index] = previous[index] >= Self.windowSize ? previous[index] - Self.windowSize : 0
        }
    }

    /// zlib's `read_buf`: moves up to `limit` input bytes to `position`.
    private func readInput(into position: Int, limit: Int) -> Int {
        let count = min(inputAvailable, limit)
        guard count > 0, let source = input else { return 0 }
        window.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.map { ($0 + position).update(from: source, count: count) }
        }
        input = source + count
        inputAvailable -= count
        return count
    }

    /// zlib 1.2.5's `fill_window`.
    private func fillWindow() {
        let size = Self.windowSize
        repeat {
            var more = 2 * size - lookahead - stringStart
            if stringStart >= size + Self.maxDistance {
                window.withUnsafeMutableBufferPointer { buffer in
                    buffer.baseAddress.map { $0.update(from: $0 + size, count: size) }
                }
                matchStart -= size
                stringStart -= size
                blockStart -= size
                slideHash()
                more += size
            }
            if inputAvailable == 0 { return }
            lookahead += readInput(into: stringStart + lookahead, limit: more)
            if lookahead >= Self.minMatch {
                hash = Int(window[stringStart])
                updateHash(window[stringStart + 1])
            }
        } while lookahead < Self.minLookahead && inputAvailable != 0

        if highWater < 2 * size {
            let current = stringStart + lookahead
            if highWater < current {
                let count = min(2 * size - current, Self.windowInit)
                for index in current..<(current + count) { window[index] = 0 }
                highWater = current + count
            } else if highWater < current + Self.windowInit {
                let count = min(current + Self.windowInit - highWater, 2 * size - highWater)
                for index in highWater..<(highWater + count) { window[index] = 0 }
                highWater += count
            }
        }
    }

    private func longestMatch(_ start: Int) -> Int {
        var chain = Self.maxChain
        let scanStart = stringStart
        var bestLength = previousLength
        var nice = Self.niceLength
        let limit = stringStart > Self.maxDistance ? stringStart - Self.maxDistance : 0
        let scanEndLimit = scanStart + Self.maxMatch
        var scanEnd1 = window[scanStart + bestLength - 1]
        var scanEnd = window[scanStart + bestLength]
        if previousLength >= Self.goodLength { chain >>= 2 }
        if nice > lookahead { nice = lookahead }
        var candidate = start
        repeat {
            let match = candidate
            if window[match + bestLength] == scanEnd, window[match + bestLength - 1] == scanEnd1,
               window[match] == window[scanStart], window[match + 1] == window[scanStart + 1]
            {
                var scan = scanStart + 2
                var other = match + 2
                repeat {
                    scan += 1
                    other += 1
                } while window[scan] == window[other] && scan < scanEndLimit
                let length = Self.maxMatch - (scanEndLimit - scan)
                if length > bestLength {
                    matchStart = candidate
                    bestLength = length
                    if length >= nice { break }
                    scanEnd1 = window[scanStart + bestLength - 1]
                    scanEnd = window[scanStart + bestLength]
                }
            }
            candidate = previous[candidate & Self.windowMask]
            if candidate <= limit { break }
            chain -= 1
        } while chain != 0
        return min(bestLength, lookahead)
    }

    // MARK: deflate_slow

    /// zlib 1.2.5's lazy matcher, returning early when it needs input (no
    /// FINALIZE yet) or the output buffer fills after a block.
    private func deflateSlow(finish: Bool) -> BlockState {
        while true {
            if lookahead < Self.minLookahead {
                fillWindow()
                if lookahead < Self.minLookahead && !finish { return .needMore }
                if lookahead == 0 { break }
            }
            var hashHead = 0
            if lookahead >= Self.minMatch { hashHead = insertString(stringStart) }
            previousLength = matchLength
            previousMatch = matchStart
            matchLength = Self.minMatch - 1
            if hashHead != 0, previousLength < Self.maxLazy, stringStart - hashHead <= Self.maxDistance {
                matchLength = longestMatch(hashHead)
                if matchLength <= 5, matchLength == Self.minMatch, stringStart - matchStart > Self.tooFar {
                    matchLength = Self.minMatch - 1
                }
            }
            if previousLength >= Self.minMatch && matchLength <= previousLength {
                let maxInsert = stringStart + lookahead - Self.minMatch
                let full = trees.tallyMatch(distance: stringStart - 1 - previousMatch,
                                            lengthLess3: previousLength - Self.minMatch, limit: Self.symbolLimit)
                lookahead -= previousLength - 1
                previousLength -= 2
                repeat {
                    stringStart += 1
                    if stringStart <= maxInsert { _ = insertString(stringStart) }
                    previousLength -= 1
                } while previousLength != 0
                matchAvailable = false
                matchLength = Self.minMatch - 1
                stringStart += 1
                if full {
                    flushBlockOnly(last: false)
                    if outputAvailable == 0 { return .needMore }
                }
            } else if matchAvailable {
                if trees.tallyLiteral(window[stringStart - 1], limit: Self.symbolLimit) {
                    flushBlockOnly(last: false)
                }
                stringStart += 1
                lookahead -= 1
                if outputAvailable == 0 { return .needMore }
            } else {
                matchAvailable = true
                stringStart += 1
                lookahead -= 1
            }
        }
        if matchAvailable {
            _ = trees.tallyLiteral(window[stringStart - 1], limit: Self.symbolLimit)
            matchAvailable = false
        }
        flushBlockOnly(last: finish)
        if outputAvailable == 0 { return finish ? .finishStarted : .needMore }
        return finish ? .finishDone : .blockDone
    }
}
