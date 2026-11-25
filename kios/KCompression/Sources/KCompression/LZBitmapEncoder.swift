/// The platform's LZBITMAP encoder, byte for byte: COMPRESSION_LZBITMAP
/// levels 0, 1 and 2 (0x700, 0x701, 0x702).
///
/// The input is cut into blocks (16 KiB at level 0, 32 KiB otherwise). Each
/// block is coded as rows of eight bytes. A row either copies all eight bytes
/// from the current distance or takes a literal mask: set bits are literal
/// bytes from the pool, clear bits copy from `distance` bytes back. A row may
/// switch the distance to a candidate taken from a hash table of earlier
/// positions. Each row's code (mask plus the size of a new distance) becomes a
/// four-bit mode: one of the block's most frequent codes (its slots), or an
/// escape that carries the mask byte separately. Levels 1 and 2 run-length
/// code the modes. A block that does not shrink, or does not fit, is stored.
struct LZBitmapEncoder {
    struct Parameters: Sendable {
        let level: Int

        init?(algorithm: UInt32) {
            guard (0x700...0x702).contains(algorithm) else { return nil }
            level = Int(algorithm & 0xf)
        }

        /// The stream flags byte: 0x0C (16 KiB blocks, 13 slots, no run-length
        /// coding) at level 0, 0x09 (32 KiB blocks, 12 slots) otherwise.
        var flags: UInt8 { level == 0 ? 0x0c : 0x09 }
        var hashBits: Int { level == 0 ? 15 : 18 }
        var blockSize: Int { level == 0 ? 0x4000 : 0x8000 }
        var slotCount: Int { level == 0 ? 13 : 12 }
        var runLengthCodesModes: Bool { level != 0 }
    }

    /// Mode values below this escape the mask byte; mode n >= 3 is slot n - 3.
    static let firstSlotMode = 3
    /// Blocks shorter than this are always stored.
    static let shortestCodedBlock = 0x91
    /// The output buffer must hold at least this much.
    static let smallestCapacity = 0x23
    /// Writes stop this far before the end of the output buffer.
    static let capacityReserve = 0x1f

    /// The memory one encode call works in. Everything is reached through pointers so the row
    /// loop reads and writes it without array checks; `encode` owns it and releases it.
    private struct Workspace {
        /// The latest 16-bit position seen for each hash. Level 2 also keeps the
        /// one before it, in the entry after the hash's own.
        let table: UnsafeMutablePointer<UInt16>
        /// The hashes of the 128 positions of the batch of rows being coded.
        let hashes: UnsafeMutablePointer<Int32>
        /// The packed cost, rank and distance of each of a row's candidates at level 2.
        let candidates: UnsafeMutablePointer<Int>
        /// One block's row codes, how often each code occurs, its literal bytes and its distance bytes.
        let codes: UnsafeMutablePointer<UInt16>
        let histogram: UnsafeMutablePointer<Int32>
        let literals: UnsafeMutablePointer<UInt8>
        let distances: UnsafeMutablePointer<UInt8>

        static let codeValues = 768

        init(parameters: Parameters) {
            let tableCount = (1 << parameters.hashBits) + 8
            let rows = parameters.blockSize / 8 + 16
            table = .allocate(capacity: tableCount)
            table.initialize(repeating: 8, count: tableCount)
            hashes = .allocate(capacity: 128)
            hashes.initialize(repeating: 0, count: 128)
            candidates = .allocate(capacity: 16)
            candidates.initialize(repeating: 0, count: 16)
            codes = .allocate(capacity: rows)
            codes.initialize(repeating: 0, count: rows)
            histogram = .allocate(capacity: Self.codeValues)
            histogram.initialize(repeating: 0, count: Self.codeValues)
            literals = .allocate(capacity: rows * 8)
            literals.initialize(repeating: 0, count: rows * 8)
            distances = .allocate(capacity: rows * 2)
            distances.initialize(repeating: 0, count: rows * 2)
        }

        func deallocate() {
            table.deallocate()
            hashes.deallocate()
            candidates.deallocate()
            codes.deallocate()
            histogram.deallocate()
            literals.deallocate()
            distances.deallocate()
        }
    }

    private let parameters: Parameters
    private let input: UnsafeBufferPointer<UInt8>
    private let base: UnsafeRawPointer
    private let workspace: Workspace

    private init(parameters: Parameters, input: UnsafeBufferPointer<UInt8>, base: UnsafeRawPointer, workspace: Workspace) {
        self.parameters = parameters
        self.input = input
        self.base = base
        self.workspace = workspace
    }

    /// Encodes `input` into `output` and returns the bytes written, or 0 when
    /// the stream does not fit.
    static func encode(
        _ input: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>,
        parameters: Parameters
    ) -> Int {
        guard output.count >= smallestCapacity, let destination = output.baseAddress else { return 0 }
        let end = output.count - capacityReserve
        var stream: [UInt8] = [0x5a, 0x42, 0x4d, parameters.flags]
        var encoder: LZBitmapEncoder?
        if let base = input.baseAddress, input.count >= shortestCodedBlock {
            encoder = LZBitmapEncoder(
                parameters: parameters, input: input, base: UnsafeRawPointer(base), workspace: Workspace(parameters: parameters))
        }
        defer { encoder?.workspace.deallocate() }
        var start = 0
        while true {
            let length = min(input.count - start, parameters.blockSize)
            let offset = stream.count
            guard offset + 6 <= end else { return 0 }
            if length > 0, let block = encoder?.codedBlock(at: offset, start: start, length: length, end: end) {
                stream += block
            } else {
                guard offset + 6 + length <= end else { return 0 }
                appendLittleEndian24(length + 6, to: &stream)
                appendLittleEndian24(length, to: &stream)
                if length > 0 { stream += input[start..<(start + length)] }
            }
            start += length
            if length == 0 { break }
        }
        destination.update(from: stream, count: stream.count)
        return stream.count
    }

    private static func appendLittleEndian24(_ value: Int, to bytes: inout [UInt8]) {
        bytes += [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16)]
    }

    // MARK: Rows

    /// The eight bytes at `position`, the first in the low byte.
    @inline(__always) private func load64(_ position: Int) -> UInt64 {
        base.loadUnaligned(fromByteOffset: position, as: UInt64.self).littleEndian
    }

    /// Hashes the 128 positions from `position`: the four bytes at each, as a little-endian
    /// word, times 0x9E3779B1, keeping the top `hashBits` bits. Four positions share one load.
    @inline(__always) private func hashBatch(at position: Int, into hashes: UnsafeMutablePointer<Int32>) {
        let shift = UInt32(truncatingIfNeeded: 32 &- parameters.hashBits)
        for group in 0..<32 {
            let bytes = load64(position &+ 4 &* group)
            let words = SIMD4<UInt32>(
                UInt32(truncatingIfNeeded: bytes), UInt32(truncatingIfNeeded: bytes >> 8),
                UInt32(truncatingIfNeeded: bytes >> 16), UInt32(truncatingIfNeeded: bytes >> 24))
            let hashed = (words &* 0x9e37_79b1) &>> shift
            for lane in 0..<4 { hashes[4 &* group &+ lane] = Int32(truncatingIfNeeded: hashed[lane]) }
        }
    }

    private static let highBits: UInt64 = 0x8080_8080_8080_8080

    /// The top bit of byte k is set when byte k of `difference` is not zero; every other bit is clear.
    @inline(__always) private static func nonzeroByteMarks(_ difference: UInt64) -> UInt64 {
        let low = difference & ~highBits
        return ((low &+ ~highBits) | difference) & highBits
    }

    /// Gathers the marks of `nonzeroByteMarks` into one byte: bit k for byte k.
    @inline(__always) private static func mask(ofMarks marks: UInt64) -> Int {
        Int(((marks >> 7) &* 0x0102_0408_1020_4080) >> 56)
    }

    @inline(__always) private func insert(_ hash: Int32, _ position: Int, level: Int) {
        let entry = workspace.table + Int(hash)
        if level == 2 { entry[1] = entry[0] }
        entry[0] = UInt16(truncatingIfNeeded: position)
    }

    /// Enters the eight positions of the row at `position`, whose hashes start at `hashes`,
    /// in the order 1, 2, 3, 5, 6, 7, 4, 0.
    @inline(__always) private func insertRow(_ hashes: UnsafePointer<Int32>, at position: Int, level: Int) {
        insert(hashes[1], position &+ 1, level: level)
        insert(hashes[2], position &+ 2, level: level)
        insert(hashes[3], position &+ 3, level: level)
        insert(hashes[5], position &+ 5, level: level)
        insert(hashes[6], position &+ 6, level: level)
        insert(hashes[7], position &+ 7, level: level)
        insert(hashes[4], position &+ 4, level: level)
        insert(hashes[0], position, level: level)
    }

    /// One block's rows, held in the encoder's workspace.
    private struct BlockRows {
        /// A row code is the literal mask, plus 256 times the bytes of a new distance.
        let codes: UnsafeBufferPointer<UInt16>
        let literals: UnsafeBufferPointer<UInt8>
        let distances: UnsafeBufferPointer<UInt8>
    }

    /// The cost of each literal byte of a row (lanes 0-7) and of the row after it (lanes 8-15).
    /// Level 0 counts the row's literals; the other levels count them four times and add the
    /// next row's.
    @inline(__always) private static func literalWeights(level: Int) -> SIMD16<UInt8> {
        let row: UInt8 = level == 0 ? 1 : 4
        let next: UInt8 = level == 0 ? 0 : 1
        return SIMD16(row, row, row, row, row, row, row, row, next, next, next, next, next, next, next, next)
    }

    /// The cost of the literals that coding the 16 bytes `rows` at `position` with `distance`
    /// takes. A distance under eight overlaps the row and counts as all literals in both rows.
    @inline(__always) private func literalCost(
        _ rows: SIMD16<UInt8>, at position: Int, distance: Int, weights: SIMD16<UInt8>, allLiterals: Int
    ) -> Int {
        let earlier = base.loadUnaligned(fromByteOffset: position &- distance, as: SIMD16<UInt8>.self)
        // Every lane holds at most four, so each half's byte sum fits the top byte of a product.
        let differing = unsafeBitCast(weights.replacing(with: 0, where: rows .== earlier), to: SIMD2<UInt64>.self)
        let ones: UInt64 = 0x0101_0101_0101_0101
        let cost = Int(truncatingIfNeeded: ((differing[0] &* ones) >> 56) &+ ((differing[1] &* ones) >> 56))
        return distance < 8 ? allLiterals : cost
    }

    /// The mask of the bytes of `row`, the eight at `position`, that differ from `distance` back.
    @inline(__always) private func rowMask(_ row: UInt64, at position: Int, distance: Int) -> Int {
        guard distance >= 8 else { return 0xff }
        return Self.mask(ofMarks: Self.nonzeroByteMarks(row ^ load64(position &- distance)))
    }

    /// The distance a row switches to, or -1 to keep the current distance, whose cost for this
    /// row is `currentCost`. The row's hashes start at `hashes`; `rows` holds the row's bytes and
    /// the next row's.
    ///
    /// Candidates come from the table as it stood before this row was entered: the latest
    /// position of each hash, then (level 2) the one before it, each in the order of the row's
    /// byte offsets 0, 4, 2, 3, 1, 5, 6, 7. A candidate costs its literals and the bytes of its
    /// distance.
    @inline(__always) private func chooseDistance<Level: LZBitmapLevel>(
        _: Level.Type, at position: Int, hashes: UnsafePointer<Int32>, rows: SIMD16<UInt8>, currentCost: Int,
        weights: SIMD16<UInt8>, allLiterals: Int
    ) -> Int {
        let table = workspace.table
        let byteCost = Level.level == 0 ? 1 : 4
        // The least (cost, rank, distance) so far, packed so that the first candidate of least
        // cost compares lowest.
        var least = Int.max
        var anyExact = false
        var rank = 0
        let keys = workspace.candidates
        for depth in 0..<(Level.level == 2 ? 2 : 1) {
            var offsets: UInt64 = 0x0706_0501_0302_0400
            for _ in 0..<8 {
                let offset = Int(truncatingIfNeeded: offsets & 7)
                offsets >>= 8
                let entry = Int(table[Int(hashes[offset]) &+ depth])
                let distance = (position &+ offset &- entry) & 0xffff
                let literals = literalCost(
                    rows, at: position, distance: distance, weights: weights, allLiterals: allLiterals)
                let cost = literals &+ (distance > 255 ? 2 &* byteCost : byteCost)
                let key = cost << 20 | rank << 16 | distance
                least = min(least, key)
                if Level.level == 2 {
                    keys[rank] = key
                    anyExact = anyExact || literals == 0
                }
                rank &+= 1
            }
        }
        insertRow(hashes, at: position, level: Level.level)
        guard anyExact else {
            // The first candidate of least cost, when it beats the current distance.
            return currentCost > least >> 20 ? least & 0xffff : -1
        }
        // With a candidate that matches both rows exactly (level 2 only), the first cheapest wins
        // and an exact match keeps a four-point lead: the best cost so far less that lead, starting
        // from the current distance's cost.
        var best = currentCost
        var lead = 0
        var choice = -1
        for rank in 0..<16 {
            let cost = keys[rank] >> 20
            let distance = keys[rank] & 0xffff
            if best > cost &- lead {
                best = cost &- lead
                // No literals: the cost is that of the distance bytes alone.
                lead = cost == (distance > 255 ? 2 &* byteCost : byteCost) ? 4 : 0
                choice = distance
            }
        }
        return choice
    }

    /// Codes the rows of one block into the workspace, or returns nil once the literals would
    /// overrun `end` (the block is then stored).
    private func codeRows(start: Int, length: Int, offset: Int, end: Int) -> BlockRows? {
        // One copy of the row loop per level, so that each has its costs and table depth fixed.
        switch parameters.level {
        case 0: codeRows(Level0.self, start: start, length: length, offset: offset, end: end)
        case 1: codeRows(Level1.self, start: start, length: length, offset: offset, end: end)
        default: codeRows(Level2.self, start: start, length: length, offset: offset, end: end)
        }
    }

    private func codeRows<Level: LZBitmapLevel>(
        _: Level.Type, start: Int, length: Int, offset: Int, end: Int
    ) -> BlockRows? {
        let level = Level.level
        let codes = workspace.codes
        let histogram = workspace.histogram
        let literals = workspace.literals
        let distances = workspace.distances
        let hashes = workspace.hashes
        histogram.update(repeating: 0, count: Workspace.codeValues)
        var codeCount = 0
        var literalCount = 0
        var distanceCount = 0
        var distance = 8
        let weights = Self.literalWeights(level: level)
        let allLiterals = Int(weights.wrappedSum())
        let mainEnd = min(start + length, input.count - 16)
        var position = start
        while position + 0x80 <= mainEnd {
            guard offset + 0x8f + literalCount <= end else { return nil }
            hashBatch(at: position, into: hashes)
            let batchStart = position
            for _ in 0..<16 {
                let row = load64(position)
                if position == 0 {
                    codes[codeCount] = 0xff
                    codeCount += 1
                    histogram[0xff] += 1
                    literals.update(from: base.assumingMemoryBound(to: UInt8.self), count: 8)
                    literalCount += 8
                    position = 8
                    continue
                }
                let rowHashes = UnsafePointer(hashes + (position - batchStart))
                if row == load64(position - distance) {
                    codes[codeCount] = 0
                    codeCount += 1
                    histogram[0] += 1
                    insertRow(rowHashes, at: position, level: level)
                    position += 8
                    continue
                }
                let rows = base.loadUnaligned(fromByteOffset: position, as: SIMD16<UInt8>.self)
                // Keeping the distance costs no distance bytes.
                let currentCost = literalCost(
                    rows, at: position, distance: distance, weights: weights, allLiterals: allLiterals)
                let choice = chooseDistance(
                    Level.self, at: position, hashes: rowHashes, rows: rows, currentCost: currentCost, weights: weights,
                    allLiterals: allLiterals)
                // Both distance bytes and all eight row bytes are stored whatever the row takes, and
                // the counts advance past the ones it does take: the workspace has the room.
                let switches = choice >= 0
                distance = switches ? choice : distance
                let size = switches ? (distance > 255 ? 2 : 1) : 0
                distances[distanceCount] = UInt8(truncatingIfNeeded: distance)
                distances[distanceCount &+ 1] = UInt8(truncatingIfNeeded: distance >> 8)
                distanceCount &+= size
                let mask = rowMask(row, at: position, distance: distance)
                var shifted = row
                var remaining = mask
                for _ in 0..<8 {
                    literals[literalCount] = UInt8(truncatingIfNeeded: shifted)
                    literalCount &+= remaining & 1
                    shifted >>= 8
                    remaining >>= 1
                }
                let code = mask | size << 8
                codes[codeCount] = UInt16(truncatingIfNeeded: code)
                codeCount += 1
                histogram[code] += 1
                position += 8
            }
        }
        let tailEnd = start + ((length + 63) & ~63)
        guard offset + 15 + literalCount + (tailEnd - position) <= end else { return nil }
        while position < tailEnd {
            var mask = 0
            for k in 0..<8 {
                let at = position + k
                if at < input.count && input[at] != input[at - distance] {
                    literals[literalCount] = input[at]
                    literalCount += 1
                    mask |= 1 << k
                }
            }
            codes[codeCount] = UInt16(truncatingIfNeeded: mask)
            codeCount += 1
            histogram[mask] += 1
            position += 8
        }
        return BlockRows(
            codes: UnsafeBufferPointer(start: codes, count: codeCount),
            literals: UnsafeBufferPointer(start: literals, count: literalCount),
            distances: UnsafeBufferPointer(start: distances, count: distanceCount))
    }

    // MARK: Blocks

    /// The block's slot codes as (count << 16 | code), most frequent first as
    /// the platform's partial quickselect leaves them; unused slots are 0.
    private func slots(_ histogram: UnsafePointer<Int32>) -> [Int] {
        var entries = (0..<Workspace.codeValues).filter { histogram[$0] > 0 }.map { Int(histogram[$0]) << 16 | $0 }
        let wanted = parameters.slotCount
        guard wanted < entries.count else {
            return entries + [Int](repeating: 0, count: wanted - entries.count)
        }
        var low = 0
        var high = entries.count
        while true {
            if entries[low] > entries[high - 1] { entries.swapAt(low, high - 1) }
            let middle = (low + high) >> 1
            if entries[middle] > entries[high - 1] { entries.swapAt(middle, high - 1) }
            if entries[middle] > entries[low] { entries.swapAt(low, middle) }
            let pivot = entries[low]
            var i = low - 1
            var j = high
            while true {
                i += 1
                while entries[i] > pivot { i += 1 }
                j -= 1
                while entries[j] < pivot { j -= 1 }
                if i >= j { break }
                entries.swapAt(i, j)
            }
            let split = j + 1
            if split == wanted { break }
            if split < wanted { low = split } else { high = split }
        }
        return Array(entries.prefix(wanted))
    }

    /// Run-length codes the modes: four equal values become the value, 15
    /// and the count of further repeats, chained while the count is 15.
    /// Runs are found in windows of 14 values.
    static func runLengthCoded(_ values: [UInt8]) -> [UInt8] {
        let count = values.count
        // Values past the end read as a pattern that never forms a run.
        let source = values + [UInt8]((0..<16).map { $0 & 1 == 0 ? 172 : 206 })
        // A window adds at most its 14 values, and a run adds fewer values than it takes.
        return [UInt8](unsafeUninitializedCapacity: count + 32) { output, written in
            var index = 0
            source.withUnsafeBytes { bytes in
                while index < count {
                    var offset = 0
                    while offset < 14 {
                        let four = bytes.loadUnaligned(fromByteOffset: index &+ offset, as: UInt32.self)
                        if four == (four & 0xff) &* 0x0101_0101 { break }
                        offset &+= 1
                    }
                    guard offset < 14 else {
                        for at in 0..<14 { output[written &+ at] = bytes[index &+ at] }
                        written &+= 14
                        index &+= 14
                        continue
                    }
                    for at in 0...offset { output[written &+ at] = bytes[index &+ at] }
                    written &+= offset &+ 1
                    index &+= offset &+ 4
                    output[written] = 15
                    written &+= 1
                    while true {
                        var repeats = 0
                        while repeats < 15 && bytes[index &- 1 &+ repeats] == bytes[index &+ repeats] { repeats &+= 1 }
                        output[written] = UInt8(repeats)
                        written &+= 1
                        index &+= repeats
                        if repeats != 15 { break }
                    }
                }
            }
            if index > count { written -= index - count }
        }
    }

    /// One compressed block (header included) starting at output `offset`, or
    /// nil when the block is to be stored.
    private func codedBlock(at offset: Int, start: Int, length: Int, end: Int) -> [UInt8]? {
        guard length >= Self.shortestCodedBlock, offset + 15 <= end,
            let rows = codeRows(start: start, length: length, offset: offset, end: end)
        else { return nil }
        var written = offset + 15 + rows.literals.count
        guard written + rows.distances.count <= end else { return nil }
        written += rows.distances.count
        let rowCount = ((length + 63) >> 3) & ~7
        var slotBits = [UInt8](repeating: 0, count: 17)
        // The mode of each row code that has a slot; 0 marks a code without one.
        var modeOfCode = [UInt8](repeating: 0, count: 768)
        for (slot, entry) in slots(workspace.histogram).enumerated() {
            guard entry >= 0x10000 else { break }
            let code = entry & 0xffff
            for bit in 0..<10 where code >> bit & 1 != 0 {
                let at = slot * 10 + bit
                slotBits[at >> 3] |= 1 << (at & 7)
            }
            modeOfCode[code] = UInt8(slot + Self.firstSlotMode)
        }
        // Every row's low code byte is stored, and the count advances past the ones that escape.
        var escapes = [UInt8](repeating: 0, count: rowCount + 1)
        var escapeCount = 0
        var modes = [UInt8](unsafeUninitializedCapacity: rowCount) { modes, count in
            for row in 0..<rowCount {
                let code = Int(rows.codes[row])
                let mode = modeOfCode[code]
                modes[row] = mode != 0 ? mode : UInt8(truncatingIfNeeded: code >> 8)
                escapes[escapeCount] = UInt8(truncatingIfNeeded: code)
                escapeCount &+= mode != 0 ? 0 : 1
            }
            count = rowCount
        }
        escapes.removeSubrange(escapeCount...)
        guard written + escapes.count <= end else { return nil }
        written += escapes.count
        guard written + rowCount / 2 <= end else { return nil }
        if parameters.runLengthCodesModes { modes = Self.runLengthCoded(modes) }
        var nibbles = [UInt8](repeating: 0, count: (modes.count + 1) / 2)
        for (index, mode) in modes.enumerated() { nibbles[index >> 1] |= mode << (4 * (index & 1)) }
        let span = 15 + rows.literals.count + rows.distances.count + escapes.count + nibbles.count + 17
        guard offset + span <= end, span < length + 6 else { return nil }
        let distancesOffset = 15 + rows.literals.count
        let escapesOffset = distancesOffset + rows.distances.count
        let modesOffset = escapesOffset + escapes.count
        var block = [UInt8]()
        block.reserveCapacity(span)
        for value in [span, length, distancesOffset, escapesOffset, modesOffset] {
            Self.appendLittleEndian24(value, to: &block)
        }
        block += rows.literals
        block += rows.distances
        block += escapes
        block += nibbles
        block += slotBits
        return block
    }
}

/// A compression level as a type, so that each level gets its own copy of the row loop with
/// its costs and table depth fixed.
private protocol LZBitmapLevel {
    static var level: Int { get }
}

private enum Level0: LZBitmapLevel {
    static var level: Int { 0 }
}

private enum Level1: LZBitmapLevel {
    static var level: Int { 1 }
}

private enum Level2: LZBitmapLevel {
    static var level: Int { 2 }
}
