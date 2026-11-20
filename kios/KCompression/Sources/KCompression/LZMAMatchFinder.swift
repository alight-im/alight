/// The LZMA encoder's match finder at preset 6: a binary tree over every
/// position (cyclic size dictionary + 1, dictionary 8 MiB), search depth 48,
/// nice length 64, fed by 2-, 3- and 4-byte hash heads built from the CRC-32
/// table: t = crc[b0] ^ b1, h2 = t & 1023, h3 = (t ^ b2 << 8) & 0xffff,
/// h4 = (t ^ b2 << 8 ^ crc[b3] << 5) & 0x3fffff.
///
/// Positions are stored offset by the cyclic size so that 0 means empty.
/// A search reports the 2-byte head (distance check on the first byte only,
/// then extended from 2), the 3-byte head when it differs, then strictly
/// longer tree matches; a nice-length match is extended to at most 273.
/// With fewer than four bytes left a position is passed over unsearched.
struct LZMAMatchFinder {
    static let dictionarySize = 1 << 23
    static let niceLength = 64
    static let depth = 48
    static let maxMatch = 273
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? (value >> 1) ^ 0xedb8_8320 : value >> 1 }
        return value
    }

    let data: [UInt8]
    let count: Int
    private let cyclicSize = dictionarySize + 1
    private let hashMask: Int
    private var heads2 = [UInt32](repeating: 0, count: 1 << 10)
    private var heads3 = [UInt32](repeating: 0, count: 1 << 16)
    private var heads4: [UInt32]
    private var tree: [UInt32]
    private var cyclicPosition = 0
    /// Next position to run through the finder.
    private(set) var readPosition = 0
    /// Positions run through the finder but not yet encoded.
    var readAhead = 0
    /// Matches of the last search as (length, distance - 1), longest last.
    private(set) var matches: [(length: Int, distance: Int)] = []

    /// `data` is the input followed by at least 8 zero bytes; `count` is the
    /// input length.
    init(data: [UInt8], count: Int) {
        self.data = data
        self.count = count
        var size = Self.dictionarySize - 1
        size |= size >> 1
        size |= size >> 2
        size |= size >> 4
        size |= size >> 8
        size >>= 1
        size |= 0xffff
        if size > 1 << 24 { size >>= 1 }
        hashMask = size
        heads4 = [UInt32](repeating: 0, count: size + 1)
        tree = [UInt32](repeating: 0, count: 2 * max(min(count, cyclicSize), 1))
    }

    var available: Int { count - readPosition }

    func matchLength(_ earlier: Int, _ position: Int, from length: Int, limit: Int) -> Int {
        var length = length
        while length < limit && data[earlier + length] == data[position + length] { length += 1 }
        return length
    }

    private func hashes(_ position: Int) -> (Int, Int, Int) {
        let mixed = Self.crcTable[Int(data[position])] ^ UInt32(data[position + 1])
        let third = UInt32(data[position + 2]) << 8
        return (Int(mixed & 1023), Int((mixed ^ third) & 0xffff),
                Int((mixed ^ third ^ (Self.crcTable[Int(data[position + 3])] << 5)) & UInt32(hashMask)))
    }

    private mutating func advance() {
        cyclicPosition += 1
        if cyclicPosition == cyclicSize { cyclicPosition = 0 }
        readPosition += 1
    }

    /// Inserts `current` into the tree below `candidate`; with `record`,
    /// appends matches longer than `best`.
    private mutating func insert(limit: Int, current: Int, candidate start: Int, best: Int, record: Bool) {
        let position = current + cyclicSize
        var pointer0 = (cyclicPosition << 1) + 1
        var pointer1 = cyclicPosition << 1
        var length0 = 0, length1 = 0
        var remaining = Self.depth
        var candidate = start
        var best = best
        while true {
            let delta = position - candidate
            if remaining == 0 || delta >= cyclicSize {
                tree[pointer0] = 0
                tree[pointer1] = 0
                return
            }
            remaining -= 1
            let pair = (cyclicPosition - delta + (delta > cyclicPosition ? cyclicSize : 0)) << 1
            let earlier = current - delta
            var length = min(length0, length1)
            if data[earlier + length] == data[current + length] {
                length = matchLength(earlier, current, from: length + 1, limit: limit)
                if record && best < length {
                    best = length
                    matches.append((length, delta - 1))
                }
                if length == limit {
                    tree[pointer1] = tree[pair]
                    tree[pointer0] = tree[pair + 1]
                    return
                }
            }
            if data[earlier + length] < data[current + length] {
                tree[pointer1] = UInt32(candidate)
                pointer1 = pair + 1
                candidate = Int(tree[pointer1])
                length1 = length
            } else {
                tree[pointer0] = UInt32(candidate)
                pointer0 = pair
                candidate = Int(tree[pointer0])
                length0 = length
            }
        }
    }

    /// Searches the next position and returns the longest match length (0
    /// for none); `matches` holds the matches.
    mutating func find() -> Int {
        matches.removeAll(keepingCapacity: true)
        readAhead += 1
        var limit = available
        if Self.niceLength <= limit {
            limit = Self.niceLength
        } else if limit < 4 {
            readPosition += 1
            return 0
        }
        let current = readPosition
        let position = current + cyclicSize
        let (hash2, hash3, hash4) = hashes(current)
        var delta2 = position - Int(heads2[hash2])
        let delta3 = position - Int(heads3[hash3])
        let candidate = Int(heads4[hash4])
        heads2[hash2] = UInt32(position)
        heads3[hash3] = UInt32(position)
        heads4[hash4] = UInt32(position)
        var best = 1
        if delta2 < cyclicSize && data[current - delta2] == data[current] {
            best = 2
            matches.append((2, delta2 - 1))
        }
        if delta2 != delta3 && delta3 < cyclicSize && data[current - delta3] == data[current] {
            best = 3
            matches.append((0, delta3 - 1))
            delta2 = delta3
        }
        if !matches.isEmpty {
            best = matchLength(current - delta2, current, from: best, limit: limit)
            matches[matches.count - 1].length = best
            if best == limit {
                insert(limit: limit, current: current, candidate: candidate, best: 0, record: false)
                advance()
                return extendedLongest()
            }
        }
        insert(limit: limit, current: current, candidate: candidate, best: max(best, 3), record: true)
        advance()
        return extendedLongest()
    }

    private func extendedLongest() -> Int {
        guard let longest = matches.last else { return 0 }
        guard longest.length == Self.niceLength else { return longest.length }
        let limit = min(available + 1, Self.maxMatch)
        let current = readPosition - 1
        return matchLength(current - longest.distance - 1, current, from: longest.length, limit: limit)
    }

    /// Inserts the next `amount` positions without searching.
    mutating func skip(_ amount: Int) {
        for _ in 0..<amount {
            readAhead += 1
            var limit = available
            if Self.niceLength <= limit {
                limit = Self.niceLength
            } else if limit < 4 {
                readPosition += 1
                continue
            }
            let current = readPosition
            let position = current + cyclicSize
            let (hash2, hash3, hash4) = hashes(current)
            let candidate = Int(heads4[hash4])
            heads2[hash2] = UInt32(position)
            heads3[hash3] = UInt32(position)
            heads4[hash4] = UInt32(position)
            insert(limit: limit, current: current, candidate: candidate, best: 0, record: false)
            advance()
        }
    }
}
