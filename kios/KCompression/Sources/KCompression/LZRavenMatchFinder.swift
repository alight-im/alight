/// The LZRAVEN encoder's match finder: a binary tree over every position of
/// the (filtered) input with a 2^23-byte window, a search depth of 48 and a
/// nice length of 64, fed by 2-, 3- and 4-byte hash heads.
///
/// Heads are pipelined. Inserting position p hashes the four bytes at p + 3
/// and parks the hashes in ring slot (p - 1) & 3; it then resolves the
/// hashes parked two positions earlier (slot (p & 3) ^ 2, the hashes of
/// p + 2) into candidates for p + 2 and makes p + 2 their newest entry. The
/// 2- and 3-byte heads keep only the low 16 bits of a position, which are
/// widened to the newest position below p + 2 with those bits.
///
/// The finder covers positions 1 up to (input length - 32); searches must
/// come in increasing order, and positions passed over are inserted
/// without a search.
struct LZRavenMatchFinder {
    static let niceLength = 64
    static let windowBits = 23
    static let depth = 48
    /// A match found at the nice length is extended up to this many bytes.
    static let longestMatch = 332

    let source: [UInt8]
    let limit: Int
    private let mask: Int
    private var tree: [UInt32]
    private var heads2 = [UInt16](repeating: 0, count: 1 << 13)
    private var heads3 = [UInt16](repeating: 0, count: 1 << 16)
    private var heads4 = [UInt32](repeating: 0, count: 1 << 20)
    /// Four slots of (2-byte, 3-byte, 4-byte) hashes, then candidates.
    private var ring = [UInt32](repeating: 0, count: 12)
    private var next = 1
    /// Matches of the last search as (distance, length), longest last.
    private(set) var matches: [(distance: Int, length: Int)] = []

    /// `source` must be the input followed by at least 16 zero bytes;
    /// `count` is the input length.
    init(source: [UInt8], count: Int) {
        self.source = source
        limit = max(count - 32, 0)
        mask = (1 << Self.windowBits) - 1
        tree = [UInt32](repeating: 0, count: 2 * max(min(1 << Self.windowBits, limit), 1))
    }

    /// Length of the match between `earlier` and `position`, continuing from
    /// `length` bytes already known to match and stopping at `cap`.
    func extend(_ earlier: Int, _ position: Int, from length: Int, cap: Int) -> Int {
        source.withUnsafeBytes { bytes in
            var length = length
            while length < cap {
                let difference = bytes.loadUnaligned(fromByteOffset: earlier + length, as: UInt64.self)
                    ^ bytes.loadUnaligned(fromByteOffset: position + length, as: UInt64.self)
                if difference != 0 {
                    return min(length + UInt64(littleEndian: difference).trailingZeroBitCount / 8, cap)
                }
                length += 8
            }
            return min(length, cap)
        }
    }

    private func word(at position: Int) -> UInt32 {
        source.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: position, as: UInt32.self)) }
    }

    private mutating func advanceHeads(_ position: Int) {
        let hashConstant: UInt32 = 0x9765_4321
        let ahead = word(at: position + 3)
        let hash4 = (((ahead & 0xffff) &* hashConstant) >> 12) ^ (ahead >> 16)
        let mixed = (ahead & 0xff) &* hashConstant
        let hash3 = ((ahead >> 8) & 0xffff) ^ (mixed >> 16)
        let hash2 = ((ahead >> 8) & 0xff) ^ (mixed >> 19)
        let target = UInt32(truncatingIfNeeded: position + 2)
        let slot = 3 * ((position & 3) ^ 2)
        let index2 = Int(ring[slot]), index3 = Int(ring[slot + 1]), index4 = Int(ring[slot + 2])
        func widen(_ low: UInt16) -> UInt32 {
            let candidate = (target & 0xffff_0000) | UInt32(low)
            return candidate >= target ? candidate &- 0x10000 : candidate
        }
        ring[slot] = widen(heads2[index2])
        ring[slot + 1] = widen(heads3[index3])
        ring[slot + 2] = heads4[index4]
        heads3[index3] = UInt16(truncatingIfNeeded: target)
        heads2[index2] = UInt16(truncatingIfNeeded: target)
        heads4[index4] = target
        let parked = 3 * ((position - 1) & 3)
        ring[parked] = hash2
        ring[parked + 1] = hash3
        ring[parked + 2] = hash4
    }

    /// Inserts `position` into the tree below `candidate`; with `record`,
    /// appends every match longer than `best`.
    private mutating func insert(_ position: Int, candidate: Int, best: Int, nice: Int, record: Bool) {
        var largerSlot = 2 * (position & mask)
        var smallerSlot = largerSlot + 1
        let cutoff = position >= mask ? position - mask : 0
        var current = candidate
        guard current > cutoff else {
            tree[largerSlot] = 0
            tree[smallerSlot] = 0
            return
        }
        var best = best
        var largerLength = 0, smallerLength = 0
        var remaining = Self.depth
        while true {
            remaining -= 1
            let pair = 2 * (current & mask)
            let length = extend(current, position, from: min(largerLength, smallerLength), cap: nice)
            if record && best < length {
                matches.append((position - current, length))
                best = length
            }
            if length >= nice {
                tree[largerSlot] = tree[pair]
                tree[smallerSlot] = tree[pair + 1]
                return
            }
            let following: UInt32
            if source[position + length] < source[current + length] {
                tree[smallerSlot] = UInt32(current)
                smallerSlot = pair
                smallerLength = length
                following = tree[pair]
            } else {
                tree[largerSlot] = UInt32(current)
                largerSlot = pair + 1
                largerLength = length
                following = tree[pair + 1]
            }
            current = Int(following)
            if remaining == 0 || current <= cutoff { break }
        }
        tree[largerSlot] = 0
        tree[smallerSlot] = 0
    }

    private mutating func skip(_ position: Int) {
        insert(position, candidate: Int(ring[3 * (position & 3) + 2]), best: 0,
               nice: min(limit - position, Self.niceLength), record: false)
        advanceHeads(position)
    }

    private mutating func searchTree(_ position: Int) {
        let slot = 3 * (position & 3)
        let candidate2 = Int(ring[slot]), candidate3 = Int(ring[slot + 1]), candidate4 = Int(ring[slot + 2])
        let nice = min(limit - position, Self.niceLength)
        matches.removeAll(keepingCapacity: true)
        let here = word(at: position)
        let threeMatch = (word(at: candidate3) ^ here) & 0xff_ffff == 0
        var start: (candidate: Int, length: Int)?
        if candidate2 != candidate3 && (word(at: candidate2) ^ here) & 0xffff == 0 {
            matches.append((position - candidate2, 2))
            if threeMatch {
                matches.append((position - candidate3, 3))
                start = (candidate3, 3)
            } else {
                start = (candidate2, 2)
            }
        } else if threeMatch {
            matches.append((position - candidate3, 3))
            start = (candidate3, 3)
        }
        var best = 3
        if let start {
            let length = extend(start.candidate, position, from: start.length, cap: nice)
            matches[matches.count - 1].length = length
            if length >= nice {
                insert(position, candidate: candidate4, best: 0, nice: nice, record: false)
                advanceHeads(position)
                return
            }
            best = length
        }
        insert(position, candidate: candidate4, best: best, nice: nice, record: true)
        advanceHeads(position)
    }

    /// Searches `position`, inserting every position before it that was not
    /// yet inserted, and returns the longest match length (0 for none). A
    /// repeated search of the last position returns the same matches.
    mutating func search(_ position: Int) -> Int {
        if position + 1 == next { return matches.last?.length ?? 0 }
        while next < position {
            skip(next)
            next += 1
        }
        searchTree(next)
        next += 1
        guard var longest = matches.last else { return 0 }
        if longest.length >= Self.niceLength {
            let cap = min(limit - position, Self.longestMatch)
            longest.length = extend(position - longest.distance, position, from: longest.length, cap: cap)
            matches[matches.count - 1] = longest
        }
        return longest.length
    }
}
