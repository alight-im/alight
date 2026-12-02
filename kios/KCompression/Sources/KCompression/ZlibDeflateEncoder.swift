/// A port of zlib's deflate for one-shot raw streams (window bits 15,
/// memory level 8, default strategy), byte-identical to the platform's
/// ZLIB levels 0-9 (algorithm values 0x200-0x209).
///
/// Level 0 is zlib's original stored-block strategy (before 1.2.11; see
/// `deflateStored`). Levels 1-3 run zlib's greedy matcher and 4-9 its lazy matcher
/// with the usual configuration table; the window, hash chains (15-bit
/// hash, shift 5), window sliding and the zeroing of bytes past the data
/// follow zlib exactly, since match choices near the end of the input see
/// them. Blocks end after 16383 symbols or at the end of the input
/// (`ZlibDeflateTrees`).
struct ZlibDeflateEncoder {
    private struct Configuration {
        let goodLength: Int
        let maxLazy: Int
        let niceLength: Int
        let maxChain: Int
    }

    private static let configurations = [
        Configuration(goodLength: 0, maxLazy: 0, niceLength: 0, maxChain: 0),
        Configuration(goodLength: 4, maxLazy: 4, niceLength: 8, maxChain: 4),
        Configuration(goodLength: 4, maxLazy: 5, niceLength: 16, maxChain: 8),
        Configuration(goodLength: 4, maxLazy: 6, niceLength: 32, maxChain: 32),
        Configuration(goodLength: 4, maxLazy: 4, niceLength: 16, maxChain: 16),
        Configuration(goodLength: 8, maxLazy: 16, niceLength: 32, maxChain: 32),
        Configuration(goodLength: 8, maxLazy: 16, niceLength: 128, maxChain: 128),
        Configuration(goodLength: 8, maxLazy: 32, niceLength: 128, maxChain: 256),
        Configuration(goodLength: 32, maxLazy: 128, niceLength: 258, maxChain: 1024),
        Configuration(goodLength: 32, maxLazy: 258, niceLength: 258, maxChain: 4096),
    ]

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

    private let level: Int
    private let configuration: Configuration
    private let input: UnsafeBufferPointer<UInt8>
    private var inputPosition = 0

    private var window = [UInt8](repeating: 0, count: 2 * windowSize)
    private var head = [Int](repeating: 0, count: 1 << hashBits)
    private var previous = [Int](repeating: 0, count: windowSize)
    private var highWater = 0
    private var hash = 0
    private var stringStart = 0
    private var blockStart = 0
    private var lookahead = 0
    private var insert = 0
    private var matchStart = 0
    private var matchLength = minMatch - 1
    private var previousLength = minMatch - 1
    private var previousMatch = 0
    private var matchAvailable = false
    private var trees = ZlibDeflateTrees()

    /// Raw deflate of `input` at `level` (0-9), or nil unless it fits in
    /// `capacity` bytes with at least one byte to spare (the platform fails
    /// a stream that fills its destination exactly).
    static func encode(_ input: UnsafeBufferPointer<UInt8>, level: Int, capacity: Int) -> [UInt8]? {
        var encoder = ZlibDeflateEncoder(input: input, level: level)
        let output = encoder.run()
        return output.count < capacity ? output : nil
    }

    private init(input: UnsafeBufferPointer<UInt8>, level: Int) {
        self.input = input
        self.level = level
        configuration = Self.configurations[level]
    }

    private mutating func run() -> [UInt8] {
        switch level {
        case 0: deflateStored()
        case 1...3: deflateFast()
        default: deflateSlow()
        }
        return trees.output
    }

    // MARK: Window

    private mutating func updateHash(_ byte: UInt8) {
        hash = ((hash << Self.hashShift) ^ Int(byte)) & Self.hashMask
    }

    /// Inserts the string at `position`, returning the previous head.
    private mutating func insertString(_ position: Int) -> Int {
        updateHash(window[position + Self.minMatch - 1])
        let match = head[hash]
        previous[position & Self.windowMask] = match
        head[hash] = position
        return match
    }

    private mutating func slideHash() {
        for index in head.indices { head[index] = head[index] >= Self.windowSize ? head[index] - Self.windowSize : 0 }
        for index in previous.indices {
            previous[index] = previous[index] >= Self.windowSize ? previous[index] - Self.windowSize : 0
        }
    }

    private mutating func fillWindow() {
        let size = Self.windowSize
        repeat {
            var more = 2 * size - lookahead - stringStart
            if stringStart >= size + Self.maxDistance {
                window.withUnsafeMutableBufferPointer { buffer in
                    let base = buffer.baseAddress!
                    (base).update(from: base + size, count: size - more)
                }
                matchStart -= size
                stringStart -= size
                blockStart -= size
                if insert > stringStart { insert = stringStart }
                slideHash()
                more += size
            }
            if inputPosition == input.count { break }
            let count = min(more, input.count - inputPosition)
            window.replaceSubrange((stringStart + lookahead)..<(stringStart + lookahead + count),
                                   with: input[inputPosition..<(inputPosition + count)])
            inputPosition += count
            lookahead += count
            if lookahead + insert >= Self.minMatch {
                var position = stringStart - insert
                hash = Int(window[position])
                updateHash(window[position + 1])
                while insert > 0 {
                    updateHash(window[position + Self.minMatch - 1])
                    previous[position & Self.windowMask] = head[hash]
                    head[hash] = position
                    position += 1
                    insert -= 1
                    if lookahead + insert < Self.minMatch { break }
                }
            }
        } while lookahead < Self.minLookahead && inputPosition != input.count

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

    private mutating func longestMatch(_ start: Int) -> Int {
        var chain = configuration.maxChain
        let scanStart = stringStart
        var bestLength = previousLength
        var nice = configuration.niceLength
        let limit = stringStart > Self.maxDistance ? stringStart - Self.maxDistance : 0
        let scanEndLimit = scanStart + Self.maxMatch
        var scanEnd1 = window[scanStart + bestLength - 1]
        var scanEnd = window[scanStart + bestLength]
        if previousLength >= configuration.goodLength { chain >>= 2 }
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

    private mutating func flushBlock(last: Bool) {
        let stored: ArraySlice<UInt8>? = blockStart >= 0 ? window[blockStart..<stringStart] : nil
        trees.flushBlock(stored: stored, level: level, last: last)
        blockStart = stringStart
    }

    // MARK: Strategies

    /// Level 0: the window fills as usual and a stored block is cut when it
    /// would reach 65531 bytes (the pending buffer less 5) or when the
    /// window is about to slide.
    private mutating func deflateStored() {
        let maxBlock = 65_531
        while true {
            if lookahead <= 1 {
                fillWindow()
                if lookahead == 0 { break }
            }
            stringStart += lookahead
            lookahead = 0
            let maxStart = blockStart + maxBlock
            if stringStart >= maxStart {
                lookahead = stringStart - maxStart
                stringStart = maxStart
                flushBlock(last: false)
            }
            if stringStart - blockStart >= Self.maxDistance { flushBlock(last: false) }
        }
        insert = 0
        flushBlock(last: true)
    }

    private mutating func deflateFast() {
        while true {
            if lookahead < Self.minLookahead {
                fillWindow()
                if lookahead == 0 { break }
            }
            var hashHead = 0
            if lookahead >= Self.minMatch { hashHead = insertString(stringStart) }
            if hashHead != 0, stringStart - hashHead <= Self.maxDistance {
                matchLength = longestMatch(hashHead)
            }
            var full: Bool
            if matchLength >= Self.minMatch {
                full = trees.tallyMatch(distance: stringStart - matchStart, lengthLess3: matchLength - Self.minMatch,
                                        limit: Self.symbolLimit)
                lookahead -= matchLength
                if matchLength <= configuration.maxLazy && lookahead >= Self.minMatch {
                    matchLength -= 1
                    repeat {
                        stringStart += 1
                        _ = insertString(stringStart)
                        matchLength -= 1
                    } while matchLength != 0
                    stringStart += 1
                } else {
                    stringStart += matchLength
                    matchLength = 0
                    hash = Int(window[stringStart])
                    updateHash(window[stringStart + 1])
                }
            } else {
                full = trees.tallyLiteral(window[stringStart], limit: Self.symbolLimit)
                lookahead -= 1
                stringStart += 1
            }
            if full { flushBlock(last: false) }
        }
        insert = min(stringStart, Self.minMatch - 1)
        flushBlock(last: true)
    }

    private mutating func deflateSlow() {
        while true {
            if lookahead < Self.minLookahead {
                fillWindow()
                if lookahead == 0 { break }
            }
            var hashHead = 0
            if lookahead >= Self.minMatch { hashHead = insertString(stringStart) }
            previousLength = matchLength
            previousMatch = matchStart
            matchLength = Self.minMatch - 1
            if hashHead != 0, previousLength < configuration.maxLazy, stringStart - hashHead <= Self.maxDistance {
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
                if full { flushBlock(last: false) }
            } else if matchAvailable {
                let full = trees.tallyLiteral(window[stringStart - 1], limit: Self.symbolLimit)
                if full { flushBlock(last: false) }
                stringStart += 1
                lookahead -= 1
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
        insert = min(stringStart, Self.minMatch - 1)
        flushBlock(last: true)
    }
}
