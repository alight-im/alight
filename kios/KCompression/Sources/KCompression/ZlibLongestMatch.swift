/// zlib's `longest_match`, shared by the buffer and stream deflate encoders.
enum ZlibLongestMatch {
    private static let windowSize = 1 << 15
    private static let windowMask = windowSize - 1
    private static let minMatch = 3
    private static let maxMatch = 258
    private static let maxDistance = windowSize - (maxMatch + minMatch + 1)

    /// Walks the hash chain from `start` for the longest match of the string at `scanStart`.
    ///
    /// Returns the match length, capped at `lookahead`, and the position of the match when one
    /// longer than `previousLength` was found (nil leaves the caller's match start unchanged).
    /// A candidate is examined only when its bytes at the current best length and the one before,
    /// and its first two bytes, equal the string's; its length is then the index of the first
    /// differing byte from the fourth on, at most 258. The chain is followed `maxChain` times, a
    /// quarter of that when `previousLength` reaches `goodLength`, and stops at a match of
    /// `niceLength` (or `lookahead` when smaller) or at a candidate farther back than the window
    /// allows.
    @inline(__always)
    static func find(
        window: [UInt8], previous: [Int], start: Int, scanStart: Int, previousLength: Int, lookahead: Int,
        maxChain: Int, goodLength: Int, niceLength: Int
    ) -> (length: Int, position: Int?) {
        window.withUnsafeBufferPointer { windowBuffer in
            previous.withUnsafeBufferPointer { previousBuffer in
                guard let bytes = windowBuffer.baseAddress, let chainLinks = previousBuffer.baseAddress else {
                    return (Swift.min(previousLength, lookahead), nil)
                }
                precondition(scanStart + maxMatch < windowBuffer.count && start < scanStart && previousLength >= 1)
                var chain = previousLength >= goodLength ? maxChain >> 2 : maxChain
                var bestLength = previousLength
                var position: Int?
                let nice = Swift.min(niceLength, lookahead)
                let limit = scanStart > maxDistance ? scanStart - maxDistance : 0
                // Whole words are compared while eight bytes of the longer string stay in the window.
                let wordEnd = Swift.min(maxMatch, windowBuffer.count - scanStart) - 8
                let scan = UnsafeRawPointer(bytes + scanStart)
                let firstTwo = scan.loadUnaligned(as: UInt16.self)
                var scanEnd = scan.loadUnaligned(fromByteOffset: bestLength - 1, as: UInt16.self)
                var candidate = start
                repeat {
                    let match = UnsafeRawPointer(bytes + candidate)
                    if match.loadUnaligned(fromByteOffset: bestLength - 1, as: UInt16.self) == scanEnd,
                        match.loadUnaligned(as: UInt16.self) == firstTwo
                    {
                        var length = 3
                        var differs = false
                        while length <= wordEnd {
                            let difference =
                                scan.loadUnaligned(fromByteOffset: length, as: UInt64.self)
                                ^ match.loadUnaligned(fromByteOffset: length, as: UInt64.self)
                            if difference != 0 {
                                length += UInt64(littleEndian: difference).trailingZeroBitCount >> 3
                                differs = true
                                break
                            }
                            length += 8
                        }
                        if !differs {
                            while length < maxMatch, bytes[scanStart + length] == bytes[candidate + length] { length += 1 }
                        }
                        if length > bestLength {
                            position = candidate
                            bestLength = length
                            if length >= nice { break }
                            scanEnd = scan.loadUnaligned(fromByteOffset: bestLength - 1, as: UInt16.self)
                        }
                    }
                    candidate = chainLinks[candidate & windowMask]
                    if candidate <= limit { break }
                    chain -= 1
                } while chain != 0
                return (Swift.min(bestLength, lookahead), position)
            }
        }
    }
}
