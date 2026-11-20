/// Greedy backward-reference search with one-step lazy matching, used by qualities 2-9
/// (brotli 1.0.9 `backward_references_inc.h`).
enum BrotliBackwardReferences {
    /// The distance code of `distance`, preferring the last-distance short codes (`ComputeDistanceCode`).
    static func distanceCode(_ distance: Int, maxDistance: Int, cache: [Int]) -> Int {
        if distance <= maxDistance {
            let distancePlus3 = distance + 3
            let offset0 = UInt(bitPattern: distancePlus3 &- cache[0])
            let offset1 = UInt(bitPattern: distancePlus3 &- cache[1])
            if distance == cache[0] { return 0 }
            if distance == cache[1] { return 1 }
            if offset0 < 7 { return (0x975_0468 >> (4 * Int(offset0))) & 0xF }
            if offset1 < 7 { return (0xFDB_1ACE >> (4 * Int(offset1))) & 0xF }
            if distance == cache[2] { return 2 }
            if distance == cache[3] { return 3 }
        }
        return distance + BrotliEncoderConstants.distanceShortCodes - 1
    }

    /// Appends the commands for `numBytes` bytes at `start` (`CreateBackwardReferences`).
    static func create(
        numBytes: Int, position start: Int, ringBuffer: UnsafePointer<UInt8>, mask: Int, quality: Int, lgwin: Int,
        distanceParameters: BrotliDistanceParameters, hasher: some BrotliHasher, distanceCache: inout [Int],
        lastInsertLength: inout Int, commands: inout [BrotliCommand], numLiterals: inout Int
    ) {
        let maxBackwardLimit = BrotliEncoderConstants.maxBackwardLimit(lgwin)
        var position = start
        var insertLength = lastInsertLength
        let positionEnd = position + numBytes
        let storeEnd = numBytes >= hasher.storeLookahead ? position + numBytes - hasher.storeLookahead + 1 : position
        let randomHeuristicsWindowSize = quality < 9 ? 64 : 512
        var applyRandomHeuristics = position + randomHeuristicsWindowSize
        let hashTypeLength = hasher.hashTypeLength
        let maxDistance = distanceParameters.maxDistance
        hasher.prepareDistanceCache(&distanceCache)
        while position + hashTypeLength < positionEnd {
            var maxLength = positionEnd - position
            var maxDistanceHere = min(position, maxBackwardLimit)
            var dictionaryStart = min(position, maxBackwardLimit)
            var result = BrotliSearchResult(length: 0, distance: 0, score: BrotliMatchScoring.minScore, lengthCodeDelta: 0)
            hasher.findLongestMatch(
                data: ringBuffer, mask: mask, distanceCache: distanceCache, curIx: position, maxLength: maxLength,
                maxBackward: maxDistanceHere, dictionaryDistance: dictionaryStart, maxDistance: maxDistance, &result)
            if result.score > BrotliMatchScoring.minScore {
                var delayedBackwardReferencesInRow = 0
                maxLength -= 1
                while true {
                    let costDiffLazy = 175
                    var result2 = BrotliSearchResult(
                        length: quality < 5 ? min(result.length - 1, maxLength) : 0, distance: 0,
                        score: BrotliMatchScoring.minScore, lengthCodeDelta: 0)
                    maxDistanceHere = min(position + 1, maxBackwardLimit)
                    dictionaryStart = min(position + 1, maxBackwardLimit)
                    hasher.findLongestMatch(
                        data: ringBuffer, mask: mask, distanceCache: distanceCache, curIx: position + 1,
                        maxLength: maxLength, maxBackward: maxDistanceHere, dictionaryDistance: dictionaryStart,
                        maxDistance: maxDistance, &result2)
                    if result2.score >= result.score + costDiffLazy {
                        position += 1
                        insertLength += 1
                        result = result2
                        delayedBackwardReferencesInRow += 1
                        if delayedBackwardReferencesInRow < 4 && position + hashTypeLength < positionEnd {
                            maxLength -= 1
                            continue
                        }
                    }
                    break
                }
                applyRandomHeuristics = position + 2 * result.length + randomHeuristicsWindowSize
                dictionaryStart = min(position, maxBackwardLimit)
                let code = distanceCode(result.distance, maxDistance: dictionaryStart, cache: distanceCache)
                if result.distance <= dictionaryStart && code > 0 {
                    distanceCache[3] = distanceCache[2]
                    distanceCache[2] = distanceCache[1]
                    distanceCache[1] = distanceCache[0]
                    distanceCache[0] = result.distance
                    hasher.prepareDistanceCache(&distanceCache)
                }
                commands.append(
                    BrotliCommand(
                        distanceParameters: distanceParameters, insertLength: insertLength, copyLength: result.length,
                        copyLengthCodeDelta: result.lengthCodeDelta, distanceCode: code))
                numLiterals += insertLength
                insertLength = 0
                var rangeStart = position + 2
                let rangeEnd = min(position + result.length, storeEnd)
                if result.distance < result.length >> 2 {
                    rangeStart = min(rangeEnd, max(rangeStart, position + result.length - (result.distance << 2)))
                }
                hasher.storeRange(ringBuffer, mask: mask, from: rangeStart, to: rangeEnd)
                position += result.length
            } else {
                insertLength += 1
                position += 1
                if position > applyRandomHeuristics {
                    if position > applyRandomHeuristics + 4 * randomHeuristicsWindowSize {
                        let margin = max(hasher.storeLookahead - 1, 4)
                        let positionJump = min(position + 16, positionEnd - margin)
                        while position < positionJump {
                            hasher.store(ringBuffer, mask: mask, position)
                            insertLength += 4
                            position += 4
                        }
                    } else {
                        let margin = max(hasher.storeLookahead - 1, 2)
                        let positionJump = min(position + 8, positionEnd - margin)
                        while position < positionJump {
                            hasher.store(ringBuffer, mask: mask, position)
                            insertLength += 2
                            position += 2
                        }
                    }
                }
            }
        }
        insertLength += positionEnd - position
        lastInsertLength = insertLength
    }
}
