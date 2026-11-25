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
    static let maximumDistance: [Int] = [0, 0, 0, 4_096, 65_536, 1_048_576, 1 << 31]
    private static let multiplier7: UInt64 = 0x995d_97cb_4c1d_b100
    private static let multiplier6: UInt64 = 0x5d97_cb4c_1db1_0000
    private static let multiplier5: UInt64 = 0x97cb_4c1d_b100_0000
    private static let multiplier3: UInt32 = 0x3779_b100

    private let source: UnsafePointer<UInt8>
    private let count: Int
    private let capacity: Int
    private let level: Int
    private var output = [UInt8]()
    private var streams = LZMeshSegmentStreams()
    private var recent = [Int](repeating: 1, count: 9)    // [4...7] are the recent distances
    private var savedRecent = [Int](repeating: 1, count: 9)
    private var budgetBase = 0x4000
    private var budget = 0x4000
    private var segmentStart = 0
    private var flushAt = 0x4000
    private var literalStart = 1
    private var hashBits: Int
    private var table: [Int32]
    private var table3: [Int32]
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
            guard [0, 1, 5, 9].contains(level) else { return 0 }
            var encoder = LZMeshEncoder(source: source, count: count, capacity: capacity, level: level)
            guard let encoded = encoder.run() else { return 0 }
            output = encoded
        }
        guard output.count < capacity else { return 0 }
        output.append(0xff)
        output.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: $0.count) }
        return output.count
    }

    private init(source: UnsafePointer<UInt8>, count: Int, capacity: Int, level: Int) {
        self.source = source
        self.count = count
        self.capacity = capacity
        self.level = level
        hashBits = min(level >= 9 ? 21 : 18, Int.bitWidth - (count + 1).leadingZeroBitCount + 4)
        // Level 0 codes literals only and never looks a position up.
        table = [Int32](repeating: 0, count: level == 0 ? 0 : 1 << hashBits)
        table3 = [Int32](repeating: 0, count: level == 0 ? 0 : 4_096)
        streams.literals.append(source[0])
    }

    // MARK: source access

    /// The eight bytes at `position`, little-endian; bytes past the input read as zero.
    private func load64(_ position: Int) -> UInt64 {
        if position + 8 <= count {
            return UInt64(littleEndian: UnsafeRawPointer(source + position).loadUnaligned(as: UInt64.self))
        }
        var value: UInt64 = 0
        for index in 0..<8 where position + index < count {
            value |= UInt64(source[position + index]) << UInt64(8 * index)
        }
        return value
    }

    private func load32(_ position: Int) -> UInt32 { UInt32(truncatingIfNeeded: load64(position)) }

    private func load16(_ position: Int) -> UInt32 { load32(position) & 0xffff }

    /// Match length between `a` and the earlier `b`, from `start` on.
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

    private func hash(_ value: UInt64, _ multiplier: UInt64) -> Int {
        Int((value &* multiplier) >> UInt64(64 - hashBits))
    }

    private func hash3(_ value: UInt64) -> Int {
        Int((UInt32(truncatingIfNeeded: value) &* Self.multiplier3) >> 20)
    }

    private static func cost(_ distance: Int) -> Int {
        distance == 0 ? 0 : Int.bitWidth - (distance + 7).leadingZeroBitCount + 4
    }

    // MARK: tokens

    private mutating func appendExtension(_ value: Int) {
        streams.extensions.append(UInt8(min(value, 255)))
        budget -= 1
        if value >= 255 {
            for index in 0..<4 { streams.extensions.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
            budget -= 4
        }
    }

    /// Emits literals up to `start` and a match there: `code` > 0 is a new
    /// distance, 0, -1 and -2 select recent distances 0, 1 and 2.
    private mutating func emit(_ start: Int, _ length: Int, _ code: Int) {
        let slot = code > 0 ? 4 : -code
        recent[8] = code
        let chosen = recent[slot + 4]
        for index in stride(from: slot + 3, through: slot, by: -1) { recent[index + 1] = recent[index] }
        recent[4] = chosen
        var run = start - literalStart
        streams.literals.append(contentsOf: UnsafeBufferPointer(start: source + literalStart, count: run))
        budget -= run
        literalStart = start + length
        let mask: Int
        if code > 0 {
            let biased = code + 7
            let extraBits = Int.bitWidth - biased.leadingZeroBitCount - 4
            streams.distanceCodes.append(UInt8(biased & 7 | extraBits << 3))
            streams.distanceExtras.append(UInt32(biased >> 3 & ((1 << extraBits) - 1) | 1 << extraBits))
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
        streams.tokens.append(UInt8(run << 6 | slot << 3 | field))
        budget -= 1
        let room = max(streams.tokens.count, streams.extensions.count) < 0x4000 ? budget : 0
        flushAt = room + literalStart
    }

    // MARK: segments

    /// Closes the segment at `end`; false when nothing fits (the caller then
    /// stores the whole input verbatim).
    private mutating func flush(_ end: Int) -> Bool {
        if end > literalStart {
            let run = end - literalStart
            streams.literals.append(contentsOf: UnsafeBufferPointer(start: source + literalStart, count: run))
            budget -= run
            if run >= 3 {
                appendExtension(run - 3)
                streams.tokens.append(0xc0)
            } else {
                streams.tokens.append(UInt8(run << 6))
            }
            budget -= 1
        }
        let load = streams.literals.count + streams.extensions.count + streams.tokens.count
            + 5 * streams.distanceCodes.count
        guard load >> 4 <= 0xf40, output.count + 9 <= capacity else { return false }
        let size = end - segmentStart
        let segment = streams.assemble(size: size)
        let offsetB = Int(segment[7]) | Int(segment[8]) << 8
        if output.count + segment.count > capacity || size <= offsetB {
            guard output.count + 5 + size <= capacity else { return false }
            output.append(0)
            for index in 0..<4 { output.append(UInt8(truncatingIfNeeded: size >> (8 * index))) }
            output.append(contentsOf: UnsafeBufferPointer(start: source + segmentStart, count: size))
            recent = savedRecent
        } else {
            output += segment
            savedRecent = recent
        }
        budgetBase = min(budgetBase * 2, 0xf3f0)
        budget = budgetBase
        streams = LZMeshSegmentStreams()
        segmentStart = end
        flushAt = budgetBase + end
        literalStart = end
        return true
    }

    private var budgetFlushEnd: Int {
        let width = max(streams.tokens.count, streams.extensions.count)
        return literalStart + (budget > 39 && width < 0x4000 ? budget : 0)
    }

    /// The stream without its terminator; nil when even the verbatim form does not fit.
    private mutating func run() -> [UInt8]? {
        var position = 1
        var completed = true
        while position + 9 <= count {
            if level == 0 {
                position = budget + literalStart
            } else {
                repeat {
                    position = level == 1 ? stepLevel1(position) : stepLevel5(position, fullLazy: level == 9)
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

    private mutating func insert3(_ position: Int) {
        let value = load64(position)
        table3[hash3(value)] = Int32(truncatingIfNeeded: position)
        table[hash(value, Self.multiplier5)] = Int32(truncatingIfNeeded: position)
        table[hash(value, Self.multiplier7)] = Int32(truncatingIfNeeded: position)
    }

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
        return distance < Self.maximumDistance[min(length, 6)] ? (length, distance) : (0, distance)
    }

    private func recentMatch(_ position: Int, allRecent: Bool) -> (length: Int, code: Int) {
        let word = load32(position)
        if (word ^ load32(position - recent[4])) & 0xffff == 0 {
            return (extend(position, position - recent[4], from: 2), 0)
        }
        if allRecent {
            for slot in 1...2 where word == load32(position - recent[4 + slot]) {
                return (extend(position, position - recent[4 + slot], from: 4), -slot)
            }
        }
        return (0, 0)
    }

    /// Extends a hashed match backwards over pending literals.
    private func backward(_ position: Int, _ length: Int, _ distance: Int) -> (start: Int, length: Int, moved: Bool) {
        guard position >= distance + 8, position - literalStart >= 1 else { return (position, length, false) }
        let difference = load64(position - 8) ^ load64(position - 8 - distance)
        guard difference >> 56 == 0 else { return (position, length, false) }
        let equal = min((difference | 1).leadingZeroBitCount / 8, position - literalStart)
        return (position - equal, length + equal, true)
    }

    private mutating func miss(_ position: Int) -> Int {
        inserted = position + ((position - literalStart) >> 8)
        return inserted + 1
    }

    private mutating func stepLevel1(_ position: Int) -> Int {
        let (recentLength, code) = recentMatch(position, allRecent: false)
        if recentLength != 0 {
            emit(position, recentLength, code)
            return position + recentLength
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
        guard length != 0 else { return miss(position) }
        let (start, extended, _) = backward(position, length, position - candidate)
        emit(start, extended, position - candidate)
        return start + extended
    }

    private mutating func stepLevel5(_ position: Int, fullLazy: Bool) -> Int {
        let (recentLength, code) = recentMatch(position, allRecent: true)
        if recentLength != 0 {
            emit(position, recentLength, code)
            return position + recentLength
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
        let recent0 = recent[4]
        let next = position + 1
        if load16(next) == load16(next - recent0) {
            let nextLength = extend(next, next - recent0, from: 2)
            if nextLength != 0, (length - nextLength) * 4 + 4 < distanceCost {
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
                if nextLength != 0, Self.cost(nextDistance) + (length - nextLength) * 4 + 4 < distanceCost {
                    emit(next, nextLength, nextDistance)
                    return next + nextLength
                }
            }
        }
        let later = position + 2
        if (load32(later) ^ load32(later - recent0)) & 0xff_ffff == 0 {
            let laterLength = extend(later, later - recent0, from: 3)
            if laterLength != 0, (length - laterLength) * 4 + 8 < distanceCost {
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
