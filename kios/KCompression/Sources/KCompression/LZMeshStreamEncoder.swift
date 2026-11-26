/// Builds length-limited prefix codes the way the LZMESH encoder does.
///
/// Symbols with nonzero counts are sorted by count, ascending and stable (a
/// byte-wise radix sort over the count bytes, with byte-sized bucket
/// counters). A two-queue Huffman merge then takes the lighter of the next
/// leaf and the next merged node, preferring the leaf on ties; once the
/// leaves run out, the remaining nodes pair up in creation order. Depth is
/// limited to min(bit width of the symbol count + 2, `maxLength`): counts
/// below (total >> limit) + 1 are first raised to it, and whenever a node
/// would sit at the limit the floor doubles and the code is rebuilt.
enum LZMeshHuffmanLengths {
    static func build(counts input: [UInt32], maxLength: Int, total: UInt32) -> [UInt8] {
        let alphabet = input.count
        var counts = input
        var order = (0..<alphabet).filter { counts[$0] != 0 }
        let used = order.count
        if used >= 2 {
            let merged = order.reduce(UInt32(0)) { $0 | counts[$1] }
            var shifts = [UInt32(0)]
            for byte in 1...3 where merged >> UInt32(8 * byte) != 0 { shifts.append(UInt32(8 * byte)) }
            for shift in shifts {
                var buckets = [UInt8](repeating: 0, count: 257)
                for symbol in order { buckets[Int((counts[symbol] >> shift) & 0xff) + 1] &+= 1 }
                for bucket in 1...256 { buckets[bucket] &+= buckets[bucket - 1] }
                var placed = [Int](repeating: 0, count: max(used, 256))
                for symbol in order {
                    let bucket = Int((counts[symbol] >> shift) & 0xff)
                    placed[Int(buckets[bucket])] = symbol
                    buckets[bucket] &+= 1
                }
                order = Array(placed.prefix(used))
            }
        }
        let limit = min((used == 0 ? 0 : Int.bitWidth - used.leadingZeroBitCount) + 2, maxLength)
        var floor = (total >> UInt32(limit)) &+ 1
        while true {
            for symbol in order {
                guard counts[symbol] < floor else { break }
                counts[symbol] = floor
            }
            // weights: leaves 0..<alphabet, nodes from 256, sentinel 511
            var weights = [UInt32](repeating: 0, count: 1024)
            for symbol in 0..<alphabet { weights[symbol] = counts[symbol] }
            weights[511] = .max
            let leaves = order + [511]
            // The two children of each node in 256..<created.
            var lefts = [Int](repeating: 0, count: 1024)
            var rights = [Int](repeating: 0, count: 1024)
            var leaf = 0
            var next = 256
            var created = 256
            /// The lighter of the next leaf and the next merged node, the leaf on ties.
            func take() -> Int {
                if weights[leaves[leaf]] > weights[next] {
                    next += 1
                    return next - 1
                }
                leaf += 1
                return leaves[leaf - 1]
            }
            while leaf < used {
                weights[created] = .max
                let first = take()
                let second = take()
                weights[created] = weights[first] &+ weights[second]
                lefts[created] = first
                rights[created] = second
                created += 1
            }
            while next + 2 <= created {
                lefts[created] = next
                rights[created] = next + 1
                created += 1
                next += 2
            }
            var depth = [UInt8](repeating: 0, count: 1024)
            var fits = true
            var node = next
            while node > 255 {
                guard Int(depth[node]) < limit, node < created else {
                    fits = false
                    break
                }
                depth[lefts[node]] = depth[node] + 1
                depth[rights[node]] = depth[node] + 1
                node -= 1
            }
            if fits { return Array(depth.prefix(alphabet)) }
            floor <<= 1
        }
    }

    /// Canonical codes for `lengths`, least significant bit first, packed as
    /// (length << 12) | reversed code; nil when the code is incomplete.
    static func codes(_ lengths: [UInt8]) -> [UInt32]? {
        var entries = [UInt32](repeating: 0, count: lengths.count)
        var code = 0
        for length in 1...15 {
            for (symbol, symbolLength) in lengths.enumerated() where Int(symbolLength) == length {
                var reversed = 0
                var value = code >> (16 - length)
                for _ in 0..<length {
                    reversed = reversed << 1 | value & 1
                    value >>= 1
                }
                entries[symbol] = UInt32(length << 12 | reversed)
                code += 1 << (16 - length)
            }
        }
        return code == 1 << 16 ? entries : nil
    }
}

/// The eight side-bitstream lanes an LZMESH segment is written into. Each
/// write clears the lane's bits from the write position through the end of an
/// 8-byte window, stores the whole value there and advances by the coded
/// length, so bits of a value above its coded length remain until a later
/// write; a rejected Huffman attempt rolls back positions but not bytes.
struct LZMeshLaneWriter {
    private(set) var lanes = [[UInt8]](repeating: [UInt8](repeating: 0, count: 64), count: 8)
    private(set) var positions = [Int](repeating: 0, count: 8)

    var totalBits: Int { positions.reduce(0, +) }

    mutating func write(lane: Int, value: UInt64, advance: Int) {
        let position = positions[lane]
        let byte = position >> 3
        let shift = UInt64(position & 7)
        if byte + 8 > lanes[lane].count {
            lanes[lane].append(contentsOf: [UInt8](repeating: 0, count: byte + 64 - lanes[lane].count))
        }
        lanes[lane].withUnsafeMutableBytes { bytes in
            let word = (value << shift) &+ (UInt64(bytes[byte]) & ((1 << shift) - 1))
            bytes.storeBytes(of: word.littleEndian, toByteOffset: byte, as: UInt64.self)
        }
        positions[lane] = position + advance
    }

    /// Makes room in `lane` for `entries` more values of at most `width` bits and the 8-byte
    /// window of the last one.
    private mutating func reserve(lane: Int, entries: Int, width: Int = 15) {
        let needed = (positions[lane] + width * entries) >> 3 + 8
        if needed > lanes[lane].count {
            lanes[lane].append(contentsOf: [UInt8](repeating: 0, count: needed + 64 - lanes[lane].count))
        }
    }

    /// One `write` of `entry`, (length << 12) | code, at `position` of the lane at `bytes`.
    @inline(__always) private static func write(
        _ entry: UInt32, to bytes: UnsafeMutableRawPointer, position: inout Int, carry: inout UInt64
    ) {
        write(entry, advance: Int(entry >> 12), to: bytes, position: &position, carry: &carry)
    }

    /// One `write` of `value`, advancing by `advance` (at most 32) bits, at `position` of the
    /// lane at `bytes`. `carry` holds the bits of the byte at `position` that are below it,
    /// which is what `write` reads back from the lane, so that consecutive writes do not wait
    /// on the stored bytes.
    @inline(__always) private static func write(
        _ value: UInt32, advance: Int, to bytes: UnsafeMutableRawPointer, position: inout Int, carry: inout UInt64
    ) {
        let byte = position >> 3
        let word = (UInt64(value) << UInt64(position & 7)) &+ carry
        bytes.storeBytes(of: word.littleEndian, toByteOffset: byte, as: UInt64.self)
        position &+= advance
        // The position moves by at most four bytes, so the new partial byte is in `word`.
        let moved = UInt64((position >> 3) &- byte) &* 8
        carry = (word >> moved) & ((1 << UInt64(position & 7)) &- 1)
    }

    /// Writes each of `extras`, (1 << bit count) | bits, to lane i mod 8 as `write` would,
    /// advancing by its bit count.
    mutating func writeExtras(_ extras: [UInt32]) {
        let perLane = (extras.count + 7) >> 3
        for lane in 0..<min(8, extras.count) {
            reserve(lane: lane, entries: perLane, width: 32)
            var position = positions[lane]
            lanes[lane].withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                var carry = UInt64(bytes[position >> 3]) & ((1 << UInt64(position & 7)) - 1)
                extras.withUnsafeBufferPointer { extras in
                    var index = lane
                    while index < extras.count {
                        let extra = extras[index]
                        Self.write(
                            extra, advance: UInt32.bitWidth &- 1 &- extra.leadingZeroBitCount, to: base,
                            position: &position, carry: &carry)
                        index &+= 8
                    }
                }
            }
            positions[lane] = position
        }
    }

    /// Writes the code of every byte of `data`, byte i to lane i mod 8, as `write` would one at a
    /// time. `codes` holds (length << 12) | code per byte value, lengths at most 15. Lanes do not
    /// share bytes, so four lanes are written side by side.
    private mutating func writeCodes(of data: [UInt8], with codes: [UInt32]) {
        let groups = data.count >> 3
        for lane in 0..<8 { reserve(lane: lane, entries: groups + 1) }
        data.withUnsafeBufferPointer { symbols in
            codes.withUnsafeBufferPointer { codes in
                for first in [0, 4] where groups > 0 {
                    // The four lanes leave the writer while they are written, so each has one owner.
                    var lane0 = lanes[first]
                    var lane1 = lanes[first + 1]
                    var lane2 = lanes[first + 2]
                    var lane3 = lanes[first + 3]
                    for lane in first..<(first + 4) { lanes[lane] = [] }
                    var position0 = positions[first]
                    var position1 = positions[first + 1]
                    var position2 = positions[first + 2]
                    var position3 = positions[first + 3]
                    lane0.withUnsafeMutableBytes { bytes0 in
                        lane1.withUnsafeMutableBytes { bytes1 in
                            lane2.withUnsafeMutableBytes { bytes2 in
                                lane3.withUnsafeMutableBytes { bytes3 in
                                    guard let base0 = bytes0.baseAddress, let base1 = bytes1.baseAddress,
                                        let base2 = bytes2.baseAddress, let base3 = bytes3.baseAddress
                                    else { return }
                                    var carry0 = UInt64(bytes0[position0 >> 3]) & ((1 << UInt64(position0 & 7)) - 1)
                                    var carry1 = UInt64(bytes1[position1 >> 3]) & ((1 << UInt64(position1 & 7)) - 1)
                                    var carry2 = UInt64(bytes2[position2 >> 3]) & ((1 << UInt64(position2 & 7)) - 1)
                                    var carry3 = UInt64(bytes3[position3 >> 3]) & ((1 << UInt64(position3 & 7)) - 1)
                                    var index = first
                                    for _ in 0..<groups {
                                        Self.write(codes[Int(symbols[index])], to: base0, position: &position0, carry: &carry0)
                                        Self.write(
                                            codes[Int(symbols[index &+ 1])], to: base1, position: &position1, carry: &carry1)
                                        Self.write(
                                            codes[Int(symbols[index &+ 2])], to: base2, position: &position2, carry: &carry2)
                                        Self.write(
                                            codes[Int(symbols[index &+ 3])], to: base3, position: &position3, carry: &carry3)
                                        index &+= 8
                                    }
                                }
                            }
                        }
                    }
                    lanes[first] = lane0
                    lanes[first + 1] = lane1
                    lanes[first + 2] = lane2
                    lanes[first + 3] = lane3
                    positions[first] = position0
                    positions[first + 1] = position1
                    positions[first + 2] = position2
                    positions[first + 3] = position3
                }
                // The bytes after the last whole group of eight.
                for index in (groups << 3)..<symbols.count {
                    let entry = codes[Int(symbols[index])]
                    write(lane: index & 7, value: UInt64(entry), advance: Int(entry >> 12))
                }
            }
        }
    }

    mutating func rewind(to saved: [Int]) {
        positions = saved
    }

    func laneBytes(_ lane: Int) -> ArraySlice<UInt8> {
        lanes[lane][0..<((positions[lane] + 7) >> 3)]
    }

    /// The side bitstream: the lanes back to back, then seven k-bit lane
    /// lengths (k = bit width of the OR of all eight lengths) in
    /// max(4, (7k + 12) / 8) bytes whose last byte also carries k << 3.
    func region() -> [UInt8] {
        guard totalBits > 0 else { return [] }
        var bytes = [UInt8]()
        var merged = 0
        var lengths = [Int]()
        for lane in 0..<8 {
            let slice = laneBytes(lane)
            bytes += slice
            merged |= slice.count
            lengths.append(slice.count)
        }
        let width = Int.bitWidth - merged.leadingZeroBitCount
        let size = max(4, (7 * width + 12) >> 3)
        var table = [UInt8](repeating: 0, count: size)
        var bit = 0
        for lane in 0..<7 {
            for index in 0..<width where lengths[lane] >> index & 1 != 0 {
                table[(bit + index) >> 3] |= 1 << UInt8((bit + index) & 7)
            }
            bit += width
        }
        table[size - 1] |= UInt8(width << 3)
        return bytes + table
    }

    /// How often each byte value occurs in `data`. Four tables take the bytes in turn, so that a
    /// run of one value does not wait on its own count.
    private static func histogram(_ data: [UInt8]) -> [UInt32] {
        var tables = [UInt32](repeating: 0, count: 4 * 256)
        tables.withUnsafeMutableBufferPointer { tables in
            data.withUnsafeBufferPointer { data in
                var index = 0
                while index + 4 <= data.count {
                    tables[Int(data[index])] &+= 1
                    tables[256 + Int(data[index + 1])] &+= 1
                    tables[512 + Int(data[index + 2])] &+= 1
                    tables[768 + Int(data[index + 3])] &+= 1
                    index += 4
                }
                while index < data.count {
                    tables[Int(data[index])] &+= 1
                    index += 1
                }
            }
        }
        return (0..<256).map { index in
            var count = tables[index]
            count &+= tables[256 + index]
            count &+= tables[512 + index]
            count &+= tables[768 + index]
            return count
        }
    }

    /// Writes `data` with the platform's sub-stream rules, returning its mode
    /// and any bytes stored outside the lanes: empty streams and streams of at
    /// most 10 bytes are raw (mode 0), one repeated byte is constant (mode 1),
    /// otherwise a Huffman form (mode 2) is kept only when its lane bits are
    /// fewer than eight per byte.
    mutating func append(_ data: [UInt8]) -> (mode: Int, stored: [UInt8]) {
        guard let first = data.first else { return (0, []) }
        let counts = Self.histogram(data)
        if counts[Int(first)] == UInt32(data.count) { return (1, [first]) }
        if data.count * 8 <= data.count + 73 { return (0, data) }
        let saved = positions
        let before = totalBits
        let lengths = LZMeshHuffmanLengths.build(counts: counts, maxLength: 10, total: UInt32(data.count))
        var groups: UInt64 = 0
        var packed = [UInt8]()
        for group in 0..<32 {
            let slice = lengths[(group * 8)..<(group * 8 + 8)]
            if slice.contains(where: { $0 != 0 }) {
                groups |= 1 << UInt64(group)
                packed += slice
            }
        }
        var lengthCounts = [UInt32](repeating: 0, count: 11)
        for value in packed { lengthCounts[Int(value)] += 1 }
        var lengthCode: [UInt8]
        if lengthCounts[Int(packed[0])] == UInt32(packed.count) {
            lengthCode = [UInt8](repeating: 0, count: 11)
            lengthCode[Int(packed[0])] = 1
            lengthCode[packed[0] == 0 ? 1 : 0] = 1
        } else {
            lengthCode = LZMeshHuffmanLengths.build(counts: lengthCounts, maxLength: 5, total: UInt32(packed.count))
        }
        for value in lengthCode { write(lane: 0, value: UInt64(value), advance: 3) }
        write(lane: 0, value: groups, advance: 32)
        guard let preCodes = LZMeshHuffmanLengths.codes(lengthCode), let codes = LZMeshHuffmanLengths.codes(lengths) else {
            rewind(to: saved)
            return (0, data)
        }
        writeCodes(of: packed, with: preCodes)
        writeCodes(of: data, with: codes)
        if totalBits - before >= data.count * 8 {
            rewind(to: saved)
            return (0, data)
        }
        return (2, [])
    }
}

/// The sub-streams of one LZMESH segment as the parser builds them.
struct LZMeshSegmentStreams {
    var literals = [UInt8]()
    var tokens = [UInt8]()
    var extensions = [UInt8]()
    var distanceCodes = [UInt8]()
    var distanceExtras = [UInt32]()   // (1 << extra bits) | extra

    /// The compressed segment: header, stored sub-stream bytes, side
    /// bitstream and the 10-byte stream header.
    func assemble(size: Int) -> [UInt8] {
        var lanes = LZMeshLaneWriter()
        var modes = 0
        var stored = [UInt8]()
        for (index, stream) in [literals, tokens, extensions, distanceCodes].enumerated() {
            let (mode, bytes) = lanes.append(stream)
            modes |= mode << (3 * index)
            stored += bytes
        }
        lanes.writeExtras(distanceExtras)
        let region = lanes.region()
        let offsetA = 9 + stored.count
        let offsetB = offsetA + region.count
        var segment: [UInt8] = [1]
        func le(_ value: Int, _ bytes: Int) {
            for index in 0..<bytes { segment.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
        }
        le(size, 4)
        le(offsetA, 2)
        le(offsetB, 2)
        segment += stored
        segment += region
        for value in [modes, tokens.count, extensions.count, literals.count, distanceCodes.count] { le(value, 2) }
        return segment
    }
}
