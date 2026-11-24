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

    private let parameters: Parameters
    private let input: UnsafeBufferPointer<UInt8>
    private let base: UnsafeRawPointer
    /// The latest 16-bit position seen for each hash. Level 2 also keeps the
    /// one before it, in the entry after the hash's own.
    private var table: [UInt16]
    /// Working storage for one row's candidate distances, their masks and their costs.
    private var candidates = [Int](repeating: 0, count: 16)
    private var masks = [Int](repeating: 0, count: 16)
    private var keys = [Int](repeating: 0, count: 16)

    private init(parameters: Parameters, input: UnsafeBufferPointer<UInt8>, base: UnsafeRawPointer) {
        self.parameters = parameters
        self.input = input
        self.base = base
        table = [UInt16](repeating: 8, count: (1 << parameters.hashBits) + 8)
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
        if let base = input.baseAddress {
            encoder = LZBitmapEncoder(parameters: parameters, input: input, base: UnsafeRawPointer(base))
        }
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

    @inline(__always) private func load64(_ position: Int) -> UInt64 {
        base.loadUnaligned(fromByteOffset: position, as: UInt64.self)
    }

    private func hash(_ position: Int) -> Int {
        let word = base.loadUnaligned(fromByteOffset: position, as: UInt32.self).littleEndian
        return Int((word &* 0x9e37_79b1) >> UInt32(32 - parameters.hashBits))
    }

    /// Bit k is set when byte k of `difference` is not zero.
    @inline(__always) private static func nonzeroBytes(_ difference: UInt64) -> Int {
        var bits = difference | difference >> 4
        bits &= 0x0f0f_0f0f_0f0f_0f0f
        bits |= bits >> 2
        bits &= 0x0303_0303_0303_0303
        bits |= bits >> 1
        bits &= 0x0101_0101_0101_0101
        return Int((bits &* 0x0102_0408_1020_4080) >> 56)
    }

    /// Bytes of the eight at `position` that differ from `distance` back.
    @inline(__always) private func rowMask(_ position: Int, _ distance: Int) -> Int {
        Self.nonzeroBytes(load64(position).littleEndian ^ load64(position - distance).littleEndian)
    }

    /// This row's mask in the low byte, the next row's in the high byte; a
    /// distance under eight overlaps the row and counts as all literals.
    @inline(__always) private func pairMask(_ position: Int, _ distance: Int) -> Int {
        guard distance >= 8 else { return 0xffff }
        return rowMask(position, distance) | rowMask(position + 8, distance) << 8
    }

    @inline(__always) private mutating func insert(_ hash: Int, _ position: Int) {
        if parameters.level == 2 { table[hash + 1] = table[hash] }
        table[hash] = UInt16(truncatingIfNeeded: position)
    }

    /// Enters the eight positions of the row at `position`, whose hashes start at `first` in
    /// `hashes`, in the order 1, 2, 3, 5, 6, 7, 4, 0.
    @inline(__always) private mutating func insertRow(_ hashes: [Int], _ first: Int, at position: Int) {
        insert(hashes[first + 1], position + 1)
        insert(hashes[first + 2], position + 2)
        insert(hashes[first + 3], position + 3)
        insert(hashes[first + 5], position + 5)
        insert(hashes[first + 6], position + 6)
        insert(hashes[first + 7], position + 7)
        insert(hashes[first + 4], position + 4)
        insert(hashes[first], position)
    }

    /// Sets candidate `rank` (and `rank + 8`) to the distances from `position` back to the two
    /// positions the table holds for `hash`.
    @inline(__always) private mutating func setCandidates(_ rank: Int, _ hash: Int, at position: Int) {
        candidates[rank] = (position - Int(table[hash])) & 0xffff
        candidates[rank + 8] = (position - Int(table[hash + 1])) & 0xffff
    }

    private struct BlockRows {
        var codes: [Int] = []
        var literals: [UInt8] = []
        var distances: [UInt8] = []
        var histogram = [Int](repeating: 0, count: 768)

        /// A row code: the literal mask, plus 256 times the bytes of a new distance.
        mutating func append(_ code: Int) {
            codes.append(code)
            histogram[code] += 1
        }
    }

    /// The cost of coding a row with `mask` (this row's literals in the low byte, the next
    /// row's in the high byte) after `distanceBytes` bytes of a new distance.
    @inline(__always) private func cost(_ mask: Int, distanceBytes: Int) -> Int {
        let literals = (mask & 0xff).nonzeroBitCount + distanceBytes
        return parameters.level == 0 ? literals : 4 * literals + (mask >> 8).nonzeroBitCount
    }

    /// The candidate a row switches to, as (distance, mask, distance bytes),
    /// or nil to keep the current distance. The row's hashes start at `first` in `hashes`.
    private mutating func chooseDistance(
        at position: Int, hashes: [Int], first: Int, currentMask: Int
    ) -> (distance: Int, mask: Int, size: Int)? {
        // Candidates come from the table as it stood before this row was entered: the latest
        // position of each hash, then (level 2) the one before it.
        let count = parameters.level == 2 ? 16 : 8
        // Ranked by the row's byte offsets 0, 4, 2, 3, 1, 5, 6, 7.
        setCandidates(0, hashes[first], at: position)
        setCandidates(1, hashes[first + 4], at: position + 4)
        setCandidates(2, hashes[first + 2], at: position + 2)
        setCandidates(3, hashes[first + 3], at: position + 3)
        setCandidates(4, hashes[first + 1], at: position + 1)
        setCandidates(5, hashes[first + 5], at: position + 5)
        setCandidates(6, hashes[first + 6], at: position + 6)
        setCandidates(7, hashes[first + 7], at: position + 7)
        insertRow(hashes, first, at: position)
        var exact = false
        for index in 0..<count {
            let candidate = candidates[index]
            let mask = pairMask(position, candidate)
            masks[index] = mask
            keys[index] = cost(mask, distanceBytes: candidate > 255 ? 2 : 1)
            if mask == 0 { exact = true }
        }
        let currentCost = cost(currentMask, distanceBytes: 0)
        var chosen: Int?
        if parameters.level == 2 && exact {
            // With a candidate that matches both rows exactly, the first
            // cheapest wins, and an exact match keeps a four-point lead.
            var best = currentCost
            var lead = 0
            for index in 0..<count where best > keys[index] - lead {
                best = keys[index] - lead
                lead = masks[index] == 0 ? 4 : 0
                chosen = index
            }
        } else {
            // The first candidate of least cost, when it beats the current distance.
            var least = 0
            for index in 1..<count where keys[index] < keys[least] { least = index }
            if currentCost > keys[least] { chosen = least }
        }
        guard let index = chosen else { return nil }
        let distance = candidates[index]
        return (distance, masks[index] & 0xff, distance > 255 ? 2 : 1)
    }

    /// Codes the rows of one block, or returns nil once the literals would
    /// overrun `end` (the block is then stored).
    private mutating func codeRows(start: Int, length: Int, offset: Int, end: Int) -> BlockRows? {
        var rows = BlockRows()
        var distance = 8
        let mainEnd = min(start + length, input.count - 16)
        var position = start
        var hashes = [Int](repeating: 0, count: 128)
        while position + 0x80 <= mainEnd {
            guard offset + 0x8f + rows.literals.count <= end else { return nil }
            for index in 0..<128 { hashes[index] = hash(position + index) }
            let batchStart = position
            for _ in 0..<16 {
                if position == 0 {
                    rows.append(0xff)
                    rows.literals += input[0..<8]
                    position = 8
                    continue
                }
                let first = position - batchStart
                if load64(position) == load64(position - distance) {
                    rows.append(0)
                    insertRow(hashes, first, at: position)
                    position += 8
                    continue
                }
                let currentMask = pairMask(position, distance)
                var mask = currentMask & 0xff
                var size = 0
                if let choice = chooseDistance(at: position, hashes: hashes, first: first, currentMask: currentMask) {
                    distance = choice.distance
                    mask = choice.mask
                    size = choice.size
                    rows.distances.append(UInt8(truncatingIfNeeded: distance))
                    if size == 2 { rows.distances.append(UInt8(truncatingIfNeeded: distance >> 8)) }
                }
                for k in 0..<8 where mask >> k & 1 != 0 { rows.literals.append(input[position + k]) }
                rows.append(mask | size << 8)
                position += 8
            }
        }
        let tailEnd = start + ((length + 63) & ~63)
        guard offset + 15 + rows.literals.count + (tailEnd - position) <= end else { return nil }
        while position < tailEnd {
            var mask = 0
            for k in 0..<8 {
                let at = position + k
                if at < input.count && input[at] != input[at - distance] {
                    rows.literals.append(input[at])
                    mask |= 1 << k
                }
            }
            rows.append(mask)
            position += 8
        }
        return rows
    }

    // MARK: Blocks

    /// The block's slot codes as (count << 16 | code), most frequent first as
    /// the platform's partial quickselect leaves them; unused slots are 0.
    private func slots(_ histogram: [Int]) -> [Int] {
        var entries = histogram.indices.filter { histogram[$0] > 0 }.map { histogram[$0] << 16 | $0 }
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
        let source = values + [UInt8]((0..<16).map { $0 & 1 == 0 ? 172 : 206 })
        var output = [UInt8]()
        var index = 0
        while index < count {
            var run: Int?
            for offset in 0..<14
            where source[index + offset] == source[index + offset + 1]
                && source[index + offset + 1] == source[index + offset + 2]
                && source[index + offset + 2] == source[index + offset + 3] {
                run = offset
                break
            }
            guard let offset = run else {
                output += source[index..<(index + 14)]
                index += 14
                continue
            }
            output += source[index...(index + offset)]
            index += offset + 4
            output.append(15)
            while true {
                var repeats = 0
                while repeats < 15 && source[index - 1 + repeats] == source[index + repeats] { repeats += 1 }
                output.append(UInt8(repeats))
                index += repeats
                if repeats != 15 { break }
            }
        }
        return index > count ? Array(output.dropLast(index - count)) : output
    }

    /// One compressed block (header included) starting at output `offset`, or
    /// nil when the block is to be stored.
    private mutating func codedBlock(at offset: Int, start: Int, length: Int, end: Int) -> [UInt8]? {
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
        for (slot, entry) in slots(rows.histogram).enumerated() {
            guard entry >= 0x10000 else { break }
            let code = entry & 0xffff
            for bit in 0..<10 where code >> bit & 1 != 0 {
                let at = slot * 10 + bit
                slotBits[at >> 3] |= 1 << (at & 7)
            }
            modeOfCode[code] = UInt8(slot + Self.firstSlotMode)
        }
        var modes = [UInt8]()
        var escapes = [UInt8]()
        for code in rows.codes.prefix(rowCount) {
            let mode = modeOfCode[code]
            if mode != 0 {
                modes.append(mode)
            } else {
                modes.append(UInt8(code >> 8))
                escapes.append(UInt8(code & 0xff))
            }
        }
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
