import Foundation

/// The LZMESH encoder for levels 0, 1, 5 and 9 (the low byte of the
/// algorithm value; other levels are not encodable).
///
/// The parse keeps four recent distances (move-to-front, initially all 1)
/// and splits the input into segments by a byte budget: every literal and
/// token costs one byte, every extension byte one (five for a 32-bit
/// extension) and every new distance five. The first segment's budget is
/// 16 KiB, doubling per segment up to 62,448. When the parse passes
/// `literal start + budget`, the segment closes there: pending literals form
/// a final token whose two-byte recent-distance match the decoder clips at
/// the segment end. A segment no larger than its stream-header offset, or
/// one that does not fit the destination, is stored verbatim instead.
///
/// Level 0 emits literal-only segments. Level 1 tries recent distance 0
/// (two bytes) and one 6-byte hash candidate. Levels 5 and 9 try recent
/// distances 0 (two bytes), 1 and 2 (four bytes), then 7-, 5- and 3-byte
/// hash candidates (the shorter two limited by `maximumDistance`); a match
/// found by hashing extends backwards over pending literals by up to seven
/// bytes, and one shorter than 40 bytes is compared by estimated cost
/// against a recent-distance-0 match one or two bytes later and (level 5: a
/// 7-byte candidate; level 9: all three candidates) one byte later. A miss
/// skips ahead by (position - literal start) / 256 extra bytes.
struct LZMeshEncoder {
    private static let multiplier7: UInt64 = 0x995d_97cb_4c1d_b100
    private static let multiplier6: UInt64 = 0x5d97_cb4c_1db1_0000
    private static let multiplier5: UInt64 = 0x97cb_4c1d_b100_0000
    private static let multiplier3: UInt32 = 0x3779_b100

    /// The parser's working memory, which `encode` owns for one call.
    ///
    /// A segment's sub-streams are bounded by its budget: the parser takes a step only while the
    /// budget is positive, a step spends at most the pending literals (never more than the budget
    /// plus the miss skip) and a few token bytes, and the closing literal run is at most one more
    /// budget. Tokens, extensions and distances stop the segment once 16,384 of either of the
    /// first two exist. `Memory` is sized past those bounds, and the writers check them.
    private struct Memory {
        static let literalCapacity = 0x2_4000
        static let tokenCapacity = 0x4400
        /// Bytes a short literal run may be copied past its end.
        static let literalSlack = 16

        /// `1 << hashBits` positions by 7-, 6- or 5-byte hash, then 4,096 by 3-byte hash; zero-filled.
        let table: UnsafeMutablePointer<Int32>
        let literals: UnsafeMutablePointer<UInt8>
        let tokens: UnsafeMutablePointer<UInt8>
        let extensions: UnsafeMutablePointer<UInt8>
        let distanceCodes: UnsafeMutablePointer<UInt8>
        let distanceExtras: UnsafeMutablePointer<UInt32>
        /// Nine working distances (indices 4...7 are the recent distances), then their saved copy.
        let recent: UnsafeMutablePointer<Int>

        /// Nil when the hash table cannot be allocated.
        init?(tableCount: Int) {
            guard let zeroed = calloc(max(tableCount, 1), MemoryLayout<Int32>.stride) else { return nil }
            table = zeroed.assumingMemoryBound(to: Int32.self)
            literals = .allocate(capacity: Self.literalCapacity + Self.literalSlack)
            tokens = .allocate(capacity: Self.tokenCapacity)
            extensions = .allocate(capacity: Self.tokenCapacity)
            distanceCodes = .allocate(capacity: Self.tokenCapacity)
            distanceExtras = .allocate(capacity: Self.tokenCapacity)
            recent = .allocate(capacity: 18)
            recent.initialize(repeating: 1, count: 18)
        }

        func release() {
            free(table)
            literals.deallocate()
            tokens.deallocate()
            extensions.deallocate()
            distanceCodes.deallocate()
            distanceExtras.deallocate()
            recent.deallocate()
        }
    }

    private let source: UnsafePointer<UInt8>
    private let count: Int
    private let capacity: Int
    private let level: Int
    private var output = [UInt8]()
    private let memory: Memory
    private let table: UnsafeMutablePointer<Int32>
    private let table3: UnsafeMutablePointer<Int32>
    private let recent: UnsafeMutablePointer<Int>
    private var literalCount = 0
    private var tokenCount = 0
    private var extensionCount = 0
    private var distanceCount = 0
    private var budgetBase = 0x4000
    private var budget = 0x4000
    private var segmentStart = 0
    private var flushAt = 0x4000
    private var literalStart = 1
    private let hashShift: UInt64
    private var inserted = 0

    /// Encodes `count` bytes at `level` into `destination`, returning the
    /// stream length, or 0 when it does not fit or the level is unsupported.
    static func encode(
        _ destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        _ source: UnsafePointer<UInt8>, count: Int, level: Int
    ) -> Int {
        guard count < 1 << 31 else { return 0 }
        let capacity = min(capacity, 0x7fff_ffff)
        var output = [UInt8]()
        if count > 0 {
            // empty input encodes at any level; otherwise only the four levels exist
            guard level == 0 || level == 1 || level == 5 || level == 9 else { return 0 }
            let hashBits = min(level >= 9 ? 21 : 18, Int.bitWidth - (count + 1).leadingZeroBitCount + 4)
            // Level 0 codes literals only and never looks a position up.
            guard let memory = Memory(tableCount: level == 0 ? 0 : 1 << hashBits + 4_096) else { return 0 }
            defer { memory.release() }
            var encoder = LZMeshEncoder(
                source: source, count: count, capacity: capacity, level: level, hashBits: hashBits, memory: memory)
            guard let encoded = encoder.run() else { return 0 }
            output = encoded
        }
        guard output.count < capacity else { return 0 }
        output.append(0xff)
        output.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: $0.count) }
        return output.count
    }

    private init(
        source: UnsafePointer<UInt8>, count: Int, capacity: Int, level: Int, hashBits: Int, memory: Memory
    ) {
        self.source = source
        self.count = count
        self.capacity = capacity
        self.level = level
        self.memory = memory
        hashShift = UInt64(64 - hashBits)
        table = memory.table
        table3 = level == 0 ? memory.table : memory.table + (1 << hashBits)
        recent = memory.recent
        memory.literals[0] = source[0]
        literalCount = 1
    }

    // MARK: source access

    // The parsers run only at positions with nine input bytes left, and look at most two bytes
    // ahead of one, so every load below lies inside the input.

    /// The eight bytes at `position`, little-endian; `position + 8 <= count`.
    @inline(__always)
    private func load64(_ position: Int) -> UInt64 {
        UInt64(littleEndian: UnsafeRawPointer(source).loadUnaligned(fromByteOffset: position, as: UInt64.self))
    }

    /// The four bytes at `position`, little-endian; `position + 4 <= count`.
    @inline(__always)
    private func load32(_ position: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(source).loadUnaligned(fromByteOffset: position, as: UInt32.self))
    }

    /// The two bytes at `position`, little-endian; `position + 2 <= count`.
    @inline(__always)
    private func load16(_ position: Int) -> UInt16 {
        UInt16(littleEndian: UnsafeRawPointer(source).loadUnaligned(fromByteOffset: position, as: UInt16.self))
    }

    /// Match length between `a` and the earlier `b`, from `start` on.
    @inline(__always)
    private func extend(_ a: Int, _ b: Int, from start: Int) -> Int {
        var length = start
        let remaining = count - a
        // Both words lie inside the input: b is before a, and a + length + 8 <= count.
        let base = UnsafeRawPointer(source)
        while length + 8 <= remaining {
            let difference =
                base.loadUnaligned(fromByteOffset: a + length, as: UInt64.self)
                ^ base.loadUnaligned(fromByteOffset: b + length, as: UInt64.self)
            if difference != 0 { return length + UInt64(littleEndian: difference).trailingZeroBitCount >> 3 }
            length += 8
        }
        while length < remaining, source[a + length] == source[b + length] { length += 1 }
        return length
    }

    @inline(__always)
    private func hash(_ value: UInt64, _ multiplier: UInt64) -> Int {
        Int((value &* multiplier) >> hashShift)
    }

    @inline(__always)
    private func hash3(_ value: UInt64) -> Int {
        Int((UInt32(truncatingIfNeeded: value) &* Self.multiplier3) >> 20)
    }

    @inline(__always)
    private static func cost(_ distance: Int) -> Int {
        distance == 0 ? 0 : Int.bitWidth - (distance + 7).leadingZeroBitCount + 4
    }

    /// The distance below which a hashed match of `length` bytes counts.
    @inline(__always)
    private static func maximumDistance(_ length: Int) -> Int {
        switch length {
        case ..<3: 0
        case 3: 4_096
        case 4: 65_536
        case 5: 1_048_576
        default: 1 << 31
        }
    }

    // MARK: tokens

    @inline(__always)
    private mutating func appendExtension(_ value: Int) {
        let extensions = memory.extensions + extensionCount
        if value < 255 {
            extensions[0] = UInt8(truncatingIfNeeded: value)
            extensionCount += 1
            budget -= 1
        } else {
            extensions[0] = 255
            UnsafeMutableRawPointer(extensions + 1).storeBytes(
                of: UInt32(truncatingIfNeeded: value).littleEndian, as: UInt32.self)
            extensionCount += 5
            budget -= 5
        }
    }

    /// Appends the `run` input bytes at `start` to the segment's literals.
    @inline(__always)
    private mutating func appendLiterals(from start: Int, count run: Int) {
        precondition(literalCount + run <= Memory.literalCapacity, "LZMESH segment literals exceed their bound")
        let target = memory.literals + literalCount
        if run <= Memory.literalSlack, start + Memory.literalSlack <= count {
            // A short run is copied as two words; what lands past it is overwritten or unused.
            let from = UnsafeRawPointer(source + start)
            let to = UnsafeMutableRawPointer(target)
            to.storeBytes(of: from.loadUnaligned(as: UInt64.self), as: UInt64.self)
            to.storeBytes(of: from.loadUnaligned(fromByteOffset: 8, as: UInt64.self), toByteOffset: 8, as: UInt64.self)
        } else {
            target.update(from: source + start, count: run)
        }
        literalCount += run
        budget -= run
    }

    /// Emits literals up to `start` and a match there: `code` > 0 is a new
    /// distance, 0, -1 and -2 select recent distances 0, 1 and 2.
    @inline(__always)
    private mutating func emit(_ start: Int, _ length: Int, _ code: Int) {
        precondition(
            tokenCount < Memory.tokenCapacity - 1 && extensionCount <= Memory.tokenCapacity - 16,
            "LZMESH segment tokens exceed their bound")
        let slot = code > 0 ? 4 : -code
        recent[8] = code
        let chosen = recent[slot + 4]
        recent[slot + 4] = recent[slot + 3]
        recent[slot + 3] = recent[slot + 2]
        recent[slot + 2] = recent[slot + 1]
        recent[slot + 1] = recent[slot]
        recent[4] = chosen
        var run = start - literalStart
        appendLiterals(from: literalStart, count: run)
        literalStart = start + length
        let mask: Int
        if code > 0 {
            let biased = code + 7
            let extraBits = Int.bitWidth - biased.leadingZeroBitCount - 4
            memory.distanceCodes[distanceCount] = UInt8(truncatingIfNeeded: biased & 7 | extraBits << 3)
            memory.distanceExtras[distanceCount] = UInt32(
                truncatingIfNeeded: biased >> 3 & ((1 << extraBits) - 1) | 1 << extraBits)
            distanceCount += 1
            budget -= 5
            mask = 31
        } else {
            mask = 7
        }
        if run >= 3 {
            appendExtension(run - 3)
            run = 3
        }
        var field = length - 2
        if field >= mask {
            appendExtension(field - mask)
            field = mask
        }
        memory.tokens[tokenCount] = UInt8(truncatingIfNeeded: run << 6 | slot << 3 | field)
        tokenCount += 1
        budget -= 1
        let room = max(tokenCount, extensionCount) < 0x4000 ? budget : 0
        flushAt = room + literalStart
    }

    // MARK: segments

    /// The segment's sub-streams as built so far.
    private func segmentStreams() -> LZMeshSegmentStreams {
        LZMeshSegmentStreams(
            literals: Array(UnsafeBufferPointer(start: memory.literals, count: literalCount)),
            tokens: Array(UnsafeBufferPointer(start: memory.tokens, count: tokenCount)),
            extensions: Array(UnsafeBufferPointer(start: memory.extensions, count: extensionCount)),
            distanceCodes: Array(UnsafeBufferPointer(start: memory.distanceCodes, count: distanceCount)),
            distanceExtras: Array(UnsafeBufferPointer(start: memory.distanceExtras, count: distanceCount)))
    }

    /// Closes the segment at `end`; false when nothing fits (the caller then
    /// stores the whole input verbatim).
    private mutating func flush(_ end: Int) -> Bool {
        if end > literalStart {
            let run = end - literalStart
            appendLiterals(from: literalStart, count: run)
            if run >= 3 {
                appendExtension(run - 3)
                memory.tokens[tokenCount] = 0xc0
            } else {
                memory.tokens[tokenCount] = UInt8(run << 6)
            }
            tokenCount += 1
            budget -= 1
        }
        let load = literalCount + extensionCount + tokenCount + 5 * distanceCount
        guard load >> 4 <= 0xf40, output.count + 9 <= capacity else { return false }
        let size = end - segmentStart
        let segment = segmentStreams().assemble(size: size)
        let offsetB = Int(segment[7]) | Int(segment[8]) << 8
        if output.count + segment.count > capacity || size <= offsetB {
            guard output.count + 5 + size <= capacity else { return false }
            output.append(0)
            for index in 0..<4 { output.append(UInt8(truncatingIfNeeded: size >> (8 * index))) }
            output.append(contentsOf: UnsafeBufferPointer(start: source + segmentStart, count: size))
            recent.update(from: recent + 9, count: 9)
        } else {
            output += segment
            (recent + 9).update(from: recent, count: 9)
        }
        budgetBase = min(budgetBase * 2, 0xf3f0)
        budget = budgetBase
        literalCount = 0
        tokenCount = 0
        extensionCount = 0
        distanceCount = 0
        segmentStart = end
        flushAt = budgetBase + end
        literalStart = end
        return true
    }

    private var budgetFlushEnd: Int {
        let width = max(tokenCount, extensionCount)
        return literalStart + (budget > 39 && width < 0x4000 ? budget : 0)
    }

    /// The stream without its terminator; nil when even the verbatim form does not fit.
    private mutating func run() -> [UInt8]? {
        var position = 1
        var completed = true
        while position + 9 <= count {
            switch level {
            case 0:
                position = budget + literalStart
            case 1:
                repeat { position = stepLevel1(position) } while position < flushAt && position + 9 <= count
            default:
                let fullLazy = level == 9
                repeat {
                    position = stepLevel5(position, fullLazy: fullLazy)
                } while position < flushAt && position + 9 <= count
            }
            if position + 9 > count { break }
            if !flush(budgetFlushEnd) {
                completed = false
                break
            }
        }
        if completed { completed = flush(count) }
        if !completed || output.count > count {
            guard count + 5 <= capacity else { return nil }
            output = [0]
            for index in 0..<4 { output.append(UInt8(truncatingIfNeeded: count >> (8 * index))) }
            output.append(contentsOf: UnsafeBufferPointer(start: source, count: count))
        }
        return output
    }

    // MARK: parsers

    @inline(__always)
    private func insert3(_ position: Int) {
        let value = load64(position)
        table3[hash3(value)] = Int32(truncatingIfNeeded: position)
        table[hash(value, Self.multiplier5)] = Int32(truncatingIfNeeded: position)
        table[hash(value, Self.multiplier7)] = Int32(truncatingIfNeeded: position)
    }

    @inline(__always)
    private func candidate(_ position: Int, _ value: UInt64, _ c7: Int, _ c5: Int, _ c3: Int) -> (length: Int, distance: Int) {
        if (load64(c7) ^ value) & 0x00ff_ffff_ffff_ffff == 0 {
            return (extend(position, c7, from: 7), position - c7)
        }
        if (load64(c5) ^ value) & 0xff_ffff_ffff == 0 { return shortCandidate(position, c5, from: 5) }
        if (load64(c3) ^ value) & 0xff_ffff == 0 { return shortCandidate(position, c3, from: 3) }
        return (0, 0)
    }

    /// A 5- or 3-byte hash candidate, whose match counts only within the distance its length allows.
    private func shortCandidate(_ position: Int, _ candidate: Int, from start: Int) -> (length: Int, distance: Int) {
        let length = extend(position, candidate, from: start)
        let distance = position - candidate
        return distance < Self.maximumDistance(length) ? (length, distance) : (0, distance)
    }

    /// Extends a hashed match backwards over pending literals.
    @inline(__always)
    private func backward(_ position: Int, _ length: Int, _ distance: Int) -> (start: Int, length: Int, moved: Bool) {
        guard position >= distance + 8, position - literalStart >= 1 else { return (position, length, false) }
        let difference = load64(position - 8) ^ load64(position - 8 - distance)
        guard difference >> 56 == 0 else { return (position, length, false) }
        let equal = min((difference | 1).leadingZeroBitCount / 8, position - literalStart)
        return (position - equal, length + equal, true)
    }

    @inline(__always)
    private mutating func miss(_ position: Int) -> Int {
        inserted = position + ((position - literalStart) >> 8)
        return inserted + 1
    }

    private mutating func stepLevel1(_ position: Int) -> Int {
        let recent0 = recent[4]
        if load16(position) == load16(position - recent0) {
            let length = extend(position, position - recent0, from: 2)
            emit(position, length, 0)
            return position + length
        }
        let value = load64(position)
        let key = hash(value, Self.multiplier6)
        let candidate = Int(table[key])
        inserted += 1
        if inserted < position {
            while inserted < position {
                table[hash(load64(inserted), Self.multiplier6)] = Int32(truncatingIfNeeded: inserted)
                inserted += 1
            }
            inserted = position
        }
        table[key] = Int32(truncatingIfNeeded: position)
        guard (load64(candidate) ^ value) & 0xffff_ffff_ffff == 0 else { return miss(position) }
        let length = extend(position, candidate, from: 6)
        let (start, extended, _) = backward(position, length, position - candidate)
        emit(start, extended, position - candidate)
        return start + extended
    }

    private mutating func stepLevel5(_ position: Int, fullLazy: Bool) -> Int {
        let word = load32(position)
        let recent0 = recent[4]
        if (word ^ load32(position - recent0)) & 0xffff == 0 {
            let length = extend(position, position - recent0, from: 2)
            emit(position, length, 0)
            return position + length
        }
        if word == load32(position - recent[5]) {
            let length = extend(position, position - recent[5], from: 4)
            emit(position, length, -1)
            return position + length
        }
        if word == load32(position - recent[6]) {
            let length = extend(position, position - recent[6], from: 4)
            emit(position, length, -2)
            return position + length
        }
        let value = load64(position)
        let k7 = hash(value, Self.multiplier7)
        let k5 = hash(value, Self.multiplier5)
        let k3 = hash3(value)
        let (c7, c5, c3) = (Int(table[k7]), Int(table[k5]), Int(table3[k3]))
        inserted += 1
        if inserted < position {
            while inserted < position {
                insert3(inserted)
                inserted += 1
            }
            inserted = position
        }
        table3[k3] = Int32(truncatingIfNeeded: position)
        table[k5] = Int32(truncatingIfNeeded: position)
        table[k7] = Int32(truncatingIfNeeded: position)
        let (found, distance) = candidate(position, value, c7, c5, c3)
        guard found != 0 else { return miss(position) }
        let (start, length, moved) = backward(position, found, distance)
        if moved || length > 39 {
            emit(start, length, distance)
            return start + length
        }
        let distanceCost = Self.cost(distance)
        let next = position + 1
        if load16(next) == load16(next - recent0) {
            let nextLength = extend(next, next - recent0, from: 2)
            if (length - nextLength) * 4 + 4 < distanceCost {
                emit(next, nextLength, 0)
                return next + nextLength
            }
        }
        var after: Int?
        if fullLazy {
            let nextValue = load64(next)
            let q7 = hash(nextValue, Self.multiplier7)
            let q5 = hash(nextValue, Self.multiplier5)
            let q3 = hash3(nextValue)
            let (d7, d5, d3) = (Int(table[q7]), Int(table[q5]), Int(table3[q3]))
            var catchUp = inserted + 1
            if catchUp < next {
                for pending in (inserted + 1)...position { insert3(pending) }
                catchUp = next
            }
            after = catchUp
            table3[q3] = Int32(truncatingIfNeeded: next)
            table[q5] = Int32(truncatingIfNeeded: next)
            table[q7] = Int32(truncatingIfNeeded: next)
            let (nextLength, nextDistance) = candidate(next, nextValue, d7, d5, d3)
            if nextLength != 0, Self.cost(nextDistance) + (length - nextLength) * 4 + 4 < distanceCost {
                inserted = catchUp
                emit(next, nextLength, nextDistance)
                return next + nextLength
            }
        } else {
            let nextValue = load64(next)
            let candidate = Int(table[hash(nextValue, Self.multiplier7)])
            if (load64(candidate) ^ nextValue) & 0x00ff_ffff_ffff_ffff == 0 {
                let nextDistance = next - candidate
                let nextLength = extend(next, candidate, from: 7)
                if Self.cost(nextDistance) + (length - nextLength) * 4 + 4 < distanceCost {
                    emit(next, nextLength, nextDistance)
                    return next + nextLength
                }
            }
        }
        let later = position + 2
        if (load32(later) ^ load32(later - recent0)) & 0xff_ffff == 0 {
            let laterLength = extend(later, later - recent0, from: 3)
            if (length - laterLength) * 4 + 8 < distanceCost {
                if let after { inserted = after }
                emit(later, laterLength, 0)
                return later + laterLength
            }
        }
        if let after { inserted = after }
        emit(position, length, distance)
        return position + length
    }
}
