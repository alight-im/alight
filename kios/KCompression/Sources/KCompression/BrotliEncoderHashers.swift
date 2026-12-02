/// The best match a hasher has found so far (`HasherSearchResult`).
struct BrotliSearchResult {
    var length = 0
    var distance = 0
    var score = 0
    var lengthCodeDelta = 0
}

/// Little-endian unaligned loads from the encoder's ring buffer.
@inline(__always)
func brotliLoad64(_ p: UnsafePointer<UInt8>) -> UInt64 {
    UInt64(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt64.self))
}

@inline(__always)
func brotliLoad32(_ p: UnsafePointer<UInt8>) -> UInt32 {
    UInt32(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt32.self))
}

/// Length of the common prefix of `s1` and `s2`, at most `limit` (`FindMatchLengthWithLimit`).
@inline(__always)
func brotliMatchLength(_ s1: UnsafePointer<UInt8>, _ s2: UnsafePointer<UInt8>, limit: Int) -> Int {
    var matched = 0
    var blocks = limit >> 3
    while blocks > 0 {
        let x = brotliLoad64(s2 + matched) ^ brotliLoad64(s1 + matched)
        if x != 0 { return matched + x.trailingZeroBitCount >> 3 }
        matched += 8
        blocks -= 1
    }
    var rest = limit & 7
    while rest > 0 {
        if s1[matched] != s2[matched] { return matched }
        matched += 1
        rest -= 1
    }
    return matched
}

/// Backward-reference scoring and the static dictionary search shared by the hashers (`hash.h`).
enum BrotliMatchScoring {
    static let literalByteScore = 135
    static let distanceBitPenalty = 30
    static let scoreBase = distanceBitPenalty * 8 * 8
    static let minScore = scoreBase + 100

    @inline(__always)
    static func backwardReferenceScore(length: Int, offset: Int) -> Int {
        scoreBase + literalByteScore * length - distanceBitPenalty * log2Floor(offset)
    }

    @inline(__always)
    static func scoreUsingLastDistance(length: Int) -> Int {
        literalByteScore * length + scoreBase + 15
    }

    @inline(__always)
    static func penaltyUsingLastDistance(_ shortCode: Int) -> Int {
        39 + ((0x1CA10 >> (shortCode & 0xE)) & 0xE)
    }

    /// Fills distance-cache slots 4-15 with variations of the last two distances (`PrepareDistanceCache`).
    static func prepareDistanceCache(_ cache: inout [Int], count: Int) {
        guard count > 4 else { return }
        let last = cache[0]
        cache[4] = last - 1
        cache[5] = last + 1
        cache[6] = last - 2
        cache[7] = last + 2
        cache[8] = last - 3
        cache[9] = last + 3
        if count > 10 {
            let next = cache[1]
            cache[10] = next - 1
            cache[11] = next + 1
            cache[12] = next - 2
            cache[13] = next + 2
            cache[14] = next - 3
            cache[15] = next + 3
        }
    }
}

/// Static-dictionary lookups with brotli's give-up heuristic (`SearchInStaticDictionary`).
struct BrotliStaticDictionarySearch {
    static let cutoffTransformsCount = 10
    static let cutoffTransforms: UInt64 = 0x071B_520A_DA2D_3200
    static let sizeBitsByLength: [Int] = [
        0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5, 0, 0, 0, 0, 0, 0, 0,
    ]
    static let offsetsByLength: [Int] = [
        0, 0, 0, 0, 0, 4096, 9216, 21504, 35840, 44032, 53248, 63488, 74752, 87040, 93696, 100864,
        104704, 106752, 108928, 113536, 115968, 118528, 119872, 121280, 122016, 122784, 122784, 122784,
        122784, 122784, 122784, 122784,
    ]

    var lookups = 0
    var matches = 0

    private static func testItem(
        length: Int, wordIndex: Int, data: UnsafePointer<UInt8>, maxLength: Int, maxBackward: Int, maxDistance: Int,
        _ out: inout BrotliSearchResult
    ) -> Bool {
        let offset = offsetsByLength[length] + length * wordIndex
        if length > maxLength { return false }
        let matchLength = BrotliDictionaryData.bytes.withUnsafeBufferPointer { words in
            brotliMatchLength(data, words.baseAddress! + offset, limit: length)
        }
        if matchLength + cutoffTransformsCount <= length || matchLength == 0 { return false }
        let cut = length - matchLength
        let transformID = (cut << 2) + Int((cutoffTransforms >> UInt64(cut * 6)) & 0x3F)
        let backward = maxBackward + 1 + wordIndex + (transformID << sizeBitsByLength[length])
        if backward > maxDistance { return false }
        let score = BrotliMatchScoring.backwardReferenceScore(length: matchLength, offset: backward)
        if score < out.score { return false }
        out.length = matchLength
        out.lengthCodeDelta = length - matchLength
        out.distance = backward
        out.score = score
        return true
    }

    mutating func search(
        data: UnsafePointer<UInt8>, maxLength: Int, maxBackward: Int, maxDistance: Int, _ out: inout BrotliSearchResult,
        shallow: Bool
    ) {
        if matches < lookups >> 7 { return }
        var key = Int((brotliLoad32(data) &* 0x1E35_A7BD) >> (32 - 14)) << 1
        for _ in 0..<(shallow ? 1 : 2) {
            lookups += 1
            let length = Int(BrotliStaticDictionaryHashTable.lengths[key])
            if length != 0 {
                if Self.testItem(
                    length: length, wordIndex: Int(BrotliStaticDictionaryHashTable.words[key]), data: data,
                    maxLength: maxLength, maxBackward: maxBackward, maxDistance: maxDistance, &out)
                {
                    matches += 1
                }
            }
            key += 1
        }
    }
}

/// A match finder of the brotli encoder (the `H*` hashers of `hash.h`).
protocol BrotliHasher: AnyObject {
    /// Bytes the hash reads, and so the minimum lookahead before the end (`HashTypeLength`).
    var hashTypeLength: Int { get }
    var storeLookahead: Int { get }
    var dictionary: BrotliStaticDictionarySearch { get set }
    func prepare(oneShot: Bool, inputSize: Int, data: UnsafePointer<UInt8>)
    func store(_ data: UnsafePointer<UInt8>, mask: Int, _ ix: Int)
    func prepareDistanceCache(_ cache: inout [Int])
    func findLongestMatch(
        data: UnsafePointer<UInt8>, mask: Int, distanceCache: [Int], curIx: Int, maxLength: Int, maxBackward: Int,
        dictionaryDistance: Int, maxDistance: Int, _ out: inout BrotliSearchResult)
}

extension BrotliHasher {
    func storeRange(_ data: UnsafePointer<UInt8>, mask: Int, from start: Int, to end: Int) {
        var i = start
        while i < end {
            store(data, mask: mask, i)
            i += 1
        }
    }

    /// Hashes the three positions before a new block (`StitchToPreviousBlock`).
    func stitchToPreviousBlock(numBytes: Int, position: Int, data: UnsafePointer<UInt8>, mask: Int) {
        if numBytes >= hashTypeLength - 1 && position >= 3 {
            store(data, mask: mask, position - 3)
            store(data, mask: mask, position - 2)
            store(data, mask: mask, position - 1)
        }
    }
}

/// The single-probe and few-slot hashers of qualities 2-4 (`hash_longest_match_quickly_inc.h`:
/// H2, H3, H4 and H54).
final class BrotliQuickHasher: BrotliHasher {
    let bucketBits: Int
    let bucketSweep: Int
    let hashLength: Int
    let usesDictionary: Bool
    let buckets: UnsafeMutablePointer<UInt32>
    var dictionary = BrotliStaticDictionarySearch()

    var hashTypeLength: Int { 8 }
    var storeLookahead: Int { 8 }
    private var bucketSize: Int { 1 << bucketBits }
    private var bucketMask: Int { bucketSize - 1 }
    private var sweepMask: Int { (bucketSweep - 1) << 3 }

    init(bucketBits: Int, sweepBits: Int, hashLength: Int, usesDictionary: Bool) {
        self.bucketBits = bucketBits
        bucketSweep = 1 << sweepBits
        self.hashLength = hashLength
        self.usesDictionary = usesDictionary
        buckets = .allocate(capacity: 1 << bucketBits)
        buckets.initialize(repeating: 0, count: 1 << bucketBits)
    }

    deinit { buckets.deallocate() }

    /// H2, H3, H4 or H54 by number.
    static func make(type: Int) -> BrotliQuickHasher {
        switch type {
        case 2: BrotliQuickHasher(bucketBits: 16, sweepBits: 0, hashLength: 5, usesDictionary: true)
        case 3: BrotliQuickHasher(bucketBits: 16, sweepBits: 1, hashLength: 5, usesDictionary: false)
        case 4: BrotliQuickHasher(bucketBits: 17, sweepBits: 2, hashLength: 5, usesDictionary: true)
        default: BrotliQuickHasher(bucketBits: 20, sweepBits: 2, hashLength: 7, usesDictionary: false)
        }
    }

    @inline(__always)
    private func hashBytes(_ p: UnsafePointer<UInt8>) -> Int {
        let h = (brotliLoad64(p) << UInt64(64 - 8 * hashLength)) &* 0x1E35_A7BD_1E35_A7BD
        return Int(truncatingIfNeeded: h >> UInt64(64 - bucketBits))
    }

    func prepare(oneShot: Bool, inputSize: Int, data: UnsafePointer<UInt8>) {
        if oneShot && inputSize <= bucketSize >> 5 {
            for i in 0..<inputSize {
                let key = hashBytes(data + i)
                for j in 0..<bucketSweep { buckets[(key + (j << 3)) & bucketMask] = 0 }
            }
        } else {
            buckets.update(repeating: 0, count: bucketSize)
        }
    }

    @inline(__always)
    func store(_ data: UnsafePointer<UInt8>, mask: Int, _ ix: Int) {
        let key = hashBytes(data + (ix & mask))
        if bucketSweep == 1 {
            buckets[key] = UInt32(truncatingIfNeeded: ix)
        } else {
            let off = ix & sweepMask
            buckets[(key + off) & bucketMask] = UInt32(truncatingIfNeeded: ix)
        }
    }

    func prepareDistanceCache(_ cache: inout [Int]) {}

    func findLongestMatch(
        data: UnsafePointer<UInt8>, mask: Int, distanceCache: [Int], curIx: Int, maxLength: Int, maxBackward: Int,
        dictionaryDistance: Int, maxDistance: Int, _ out: inout BrotliSearchResult
    ) {
        let bestLengthIn = out.length
        let curIxMasked = curIx & mask
        var compareChar = data[curIxMasked + bestLengthIn]
        let key = hashBytes(data + curIxMasked)
        let minScore = out.score
        var bestScore = out.score
        var bestLength = bestLengthIn
        let cachedBackward = distanceCache[0]
        out.lengthCodeDelta = 0
        if cachedBackward > 0 && cachedBackward <= curIx {
            let prevIx = (curIx - cachedBackward) & Int(UInt32(truncatingIfNeeded: mask))
            if compareChar == data[prevIx + bestLength] {
                let length = brotliMatchLength(data + prevIx, data + curIxMasked, limit: maxLength)
                if length >= 4 {
                    let score = BrotliMatchScoring.scoreUsingLastDistance(length: length)
                    if bestScore < score {
                        out.length = length
                        out.distance = cachedBackward
                        out.score = score
                        if bucketSweep == 1 {
                            buckets[key] = UInt32(truncatingIfNeeded: curIx)
                            return
                        }
                        bestLength = length
                        bestScore = score
                        compareChar = data[curIxMasked + length]
                    }
                }
            }
        }
        if bucketSweep == 1 {
            let prevPosition = Int(buckets[key])
            buckets[key] = UInt32(truncatingIfNeeded: curIx)
            let backward = curIx &- prevPosition
            let prevIx = prevPosition & Int(UInt32(truncatingIfNeeded: mask))
            if compareChar != data[prevIx + bestLengthIn] { return }
            if backward <= 0 || backward > maxBackward { return }
            let length = brotliMatchLength(data + prevIx, data + curIxMasked, limit: maxLength)
            if length >= 4 {
                let score = BrotliMatchScoring.backwardReferenceScore(length: length, offset: backward)
                if bestScore < score {
                    out.length = length
                    out.distance = backward
                    out.score = score
                    return
                }
            }
        } else {
            let keyOut = (key + (((curIx & sweepMask) >> 3) << 3)) & bucketMask
            for i in 0..<bucketSweep {
                let slot = (key + (i << 3)) & bucketMask
                let prevPosition = Int(buckets[slot])
                let backward = curIx &- prevPosition
                let prevIx = prevPosition & Int(UInt32(truncatingIfNeeded: mask))
                if compareChar != data[prevIx + bestLength] { continue }
                if backward <= 0 || backward > maxBackward { continue }
                let length = brotliMatchLength(data + prevIx, data + curIxMasked, limit: maxLength)
                if length >= 4 {
                    let score = BrotliMatchScoring.backwardReferenceScore(length: length, offset: backward)
                    if bestScore < score {
                        bestLength = length
                        out.length = length
                        compareChar = data[curIxMasked + length]
                        bestScore = score
                        out.score = score
                        out.distance = backward
                    }
                }
            }
            if usesDictionary && minScore == out.score {
                dictionary.search(
                    data: data + curIxMasked, maxLength: maxLength, maxBackward: dictionaryDistance,
                    maxDistance: maxDistance, &out, shallow: true)
            }
            buckets[keyOut] = UInt32(truncatingIfNeeded: curIx)
            return
        }
        if usesDictionary && minScore == out.score {
            dictionary.search(
                data: data + curIxMasked, maxLength: maxLength, maxBackward: dictionaryDistance,
                maxDistance: maxDistance, &out, shallow: true)
        }
    }
}

/// The bucket-chain hashers of qualities 5-9 (`hash_longest_match_inc.h` H5 with a 4-byte hash,
/// `hash_longest_match64_inc.h` H6 with a 5-byte hash).
final class BrotliChainHasher: BrotliHasher {
    let usesLongHash: Bool
    let bucketBits: Int
    let blockBits: Int
    let numLastDistancesToCheck: Int
    let hashShift: Int
    let hashMask: UInt64
    let num: UnsafeMutablePointer<UInt16>
    let buckets: UnsafeMutablePointer<UInt32>
    var dictionary = BrotliStaticDictionarySearch()

    var hashTypeLength: Int { usesLongHash ? 8 : 4 }
    var storeLookahead: Int { usesLongHash ? 8 : 4 }
    private var bucketSize: Int { 1 << bucketBits }
    private var blockSize: Int { 1 << blockBits }
    private var blockMask: Int { blockSize - 1 }

    init(usesLongHash: Bool, bucketBits: Int, blockBits: Int, hashLength: Int, numLastDistancesToCheck: Int) {
        self.usesLongHash = usesLongHash
        self.bucketBits = bucketBits
        self.blockBits = blockBits
        self.numLastDistancesToCheck = numLastDistancesToCheck
        hashShift = (usesLongHash ? 64 : 32) - bucketBits
        hashMask = ~UInt64(0) >> UInt64(64 - 8 * hashLength)
        num = .allocate(capacity: 1 << bucketBits)
        num.initialize(repeating: 0, count: 1 << bucketBits)
        buckets = .allocate(capacity: (1 << bucketBits) << blockBits)
        buckets.initialize(repeating: 0, count: (1 << bucketBits) << blockBits)
    }

    deinit {
        num.deallocate()
        buckets.deallocate()
    }

    @inline(__always)
    private func hashBytes(_ p: UnsafePointer<UInt8>) -> Int {
        if usesLongHash {
            let h = (brotliLoad64(p) & hashMask) &* 0x1FE3_5A7B_D357_9BD3
            return Int(truncatingIfNeeded: UInt32(truncatingIfNeeded: h >> UInt64(hashShift)))
        }
        return Int((brotliLoad32(p) &* 0x1E35_A7BD) >> UInt32(hashShift))
    }

    func prepare(oneShot: Bool, inputSize: Int, data: UnsafePointer<UInt8>) {
        if oneShot && inputSize <= bucketSize >> 6 {
            for i in 0..<inputSize { num[hashBytes(data + i)] = 0 }
        } else {
            num.update(repeating: 0, count: bucketSize)
        }
    }

    @inline(__always)
    func store(_ data: UnsafePointer<UInt8>, mask: Int, _ ix: Int) {
        let key = hashBytes(data + (ix & mask))
        let minorIx = Int(num[key]) & blockMask
        buckets[minorIx + (key << blockBits)] = UInt32(truncatingIfNeeded: ix)
        num[key] &+= 1
    }

    func prepareDistanceCache(_ cache: inout [Int]) {
        BrotliMatchScoring.prepareDistanceCache(&cache, count: numLastDistancesToCheck)
    }

    func findLongestMatch(
        data: UnsafePointer<UInt8>, mask: Int, distanceCache: [Int], curIx: Int, maxLength: Int, maxBackward: Int,
        dictionaryDistance: Int, maxDistance: Int, _ out: inout BrotliSearchResult
    ) {
        let curIxMasked = curIx & mask
        let minScore = out.score
        var bestScore = out.score
        var bestLength = out.length
        out.length = 0
        out.lengthCodeDelta = 0
        for i in 0..<numLastDistancesToCheck {
            let backward = distanceCache[i]
            if backward <= 0 || backward > curIx { continue }
            if backward > maxBackward { continue }
            let prevIx = (curIx - backward) & mask
            if curIxMasked + bestLength > mask || prevIx + bestLength > mask
                || data[curIxMasked + bestLength] != data[prevIx + bestLength]
            {
                continue
            }
            let length = brotliMatchLength(data + prevIx, data + curIxMasked, limit: maxLength)
            if length >= 3 || (length == 2 && i < 2) {
                var score = BrotliMatchScoring.scoreUsingLastDistance(length: length)
                if bestScore < score {
                    if i != 0 { score -= BrotliMatchScoring.penaltyUsingLastDistance(i) }
                    if bestScore < score {
                        bestScore = score
                        bestLength = length
                        out.length = bestLength
                        out.distance = backward
                        out.score = bestScore
                    }
                }
            }
        }
        let key = hashBytes(data + curIxMasked)
        let bucket = buckets + (key << blockBits)
        let count = Int(num[key])
        let down = count > blockSize ? count - blockSize : 0
        var i = count
        while i > down {
            i -= 1
            let prevPosition = Int(bucket[i & blockMask])
            let backward = curIx &- prevPosition
            if backward > maxBackward || backward < 0 { break }
            let prevIx = prevPosition & mask
            if curIxMasked + bestLength > mask || prevIx + bestLength > mask
                || data[curIxMasked + bestLength] != data[prevIx + bestLength]
            {
                continue
            }
            let length = brotliMatchLength(data + prevIx, data + curIxMasked, limit: maxLength)
            if length >= 4 {
                let score = BrotliMatchScoring.backwardReferenceScore(length: length, offset: backward)
                if bestScore < score {
                    bestScore = score
                    bestLength = length
                    out.length = bestLength
                    out.distance = backward
                    out.score = bestScore
                }
            }
        }
        bucket[count & blockMask] = UInt32(truncatingIfNeeded: curIx)
        num[key] &+= 1
        if minScore == out.score {
            dictionary.search(
                data: data + curIxMasked, maxLength: maxLength, maxBackward: dictionaryDistance,
                maxDistance: maxDistance, &out, shallow: false)
        }
    }
}
