/// Decoder for Microsoft "LZ77+Huffman" ([MS-XCA] sections 2.1 and 2.2) that
/// reproduces Apple libcompression's `compression_decode_buffer` with algorithm
/// value `0xC20` exactly: the same return value and the same bytes in
/// `destination[0 ..< result]`.
///
/// ## Format
/// The stream is a sequence of blocks. Each block starts with a 256-byte table of
/// 512 four-bit code lengths (symbol `2i` in the low nibble of byte `i`, symbol
/// `2i + 1` in the high nibble; 0 means unused). Lengths form a canonical prefix
/// code of at most 15 bits: shorter codes first, and within a length, smaller
/// symbols first. The code must be complete; an over-subscribed, incomplete or
/// empty code makes the whole call fail.
///
/// The bit stream follows as little-endian 16-bit words read most significant bit
/// first. Two words prime a 32-bit register; another word is pulled in whenever
/// fewer than 16 unread bits remain past the current symbol.
///
/// Symbols 0–255 are literals. Symbol `256 + (D << 4) + L` is a match: `L < 15` is
/// the length minus 3; `L == 15` reads an extra byte `b` from the byte stream (at
/// the current input position), `b < 255` gives `15 + b`, otherwise a 16-bit word
/// `w` follows, used as is when nonzero (it must be at least 15), else a 32-bit word
/// follows (also at least 15). The distance is `(1 << D) | next D bits`.
/// Symbol 256 at the exact end of the input ends the stream.
///
/// ## Rules Apple applies (and this port reproduces)
/// - Each block decodes until the output has grown by 65,536 bytes or reaches
///   `capacity`; a match may run past the block boundary (but never past `capacity`).
/// - At a block end the decoder peeks the next symbol: if it is symbol 256 but its
///   code is longer than the bits held, two more input bytes are consumed. If the
///   input is then exactly exhausted, the call returns the bytes produced so far.
///   Otherwise another block (table) follows.
/// - When fewer than 256 bytes remain for a new table, the call returns `capacity`
///   if the output filled the destination exactly, and 0 otherwise. A full
///   destination keeps parsing tables (decoding no symbols) until this point, so
///   a cut destination returns `capacity` or 0 depending on the following input.
/// - Every other failure returns 0: an invalid code, a bit refill or length byte
///   past the input, a length word below 15, a distance reaching before the start of
///   the output, or a match longer than the space left in the destination.
/// - Literals never fail; a literal that would overflow cannot happen because each
///   block stops at `capacity`.
enum LZ77HuffmanBufferDecoder {
    /// Decodes `count` bytes at `source` into at most `capacity` bytes at
    /// `destination` and returns the number of bytes produced, or 0 on error.
    /// Never traps and never reads or writes outside the two buffers.
    static func decode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        guard count >= 0, capacity >= 0 else { return 0 }
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: DecodingTable.entryCount) { entries in
            entries.initialize(repeating: 0)
            var decoder = StreamDecoder(
                input: UnsafeBufferPointer(start: source, count: count),
                output: UnsafeMutableBufferPointer(start: destination, count: capacity),
                table: DecodingTable(entries: entries)
            )
            return decoder.run() ?? 0
        }
    }
}

/// Apple's scratch layout for the Huffman decoding table, kept contiguous so
/// any write that would overrun one region lands where Apple's would.
///
/// - Entries `0 ..< 0x400`: root table indexed by the top 10 bits. A value below
///   `0x4000` is `(symbol << 4) | length`; a larger value is `(base << 4) | maxLength`
///   pointing at a secondary table of `1 << (maxLength - 10)` entries.
/// - Entries `0x400 ..< 0x800`: secondary tables, allocated in build order.
/// - Entries `0x800 ..< 0xA00`: symbols sorted by (length, symbol) as
///   `(symbol << 4) | length`, unused symbols last.
private struct DecodingTable {
    static let rootCount = 0x400
    static let secondaryLimit = 0x800
    static let sortedBase = 0x800
    static let entryCount = 0xA00

    let entries: UnsafeMutableBufferPointer<UInt16>

    /// Builds the table from the 256 packed length bytes at `lengths`.
    /// Returns `false` when Apple rejects the code.
    func build(lengths: UnsafePointer<UInt8>) -> Bool {
        var counts = [UInt16](repeating: 0, count: 17)
        for byte in 0 ..< 256 {
            counts[Int(lengths[byte] & 15) &+ 1] &+= 1
            counts[Int(lengths[byte] >> 4) &+ 1] &+= 1
        }
        // counts[l] becomes the first sorted slot for length l (1...15);
        // counts[0] (unused symbols) starts after every used symbol.
        counts[1] = 0
        for length in 2 ... 16 { counts[length] &+= counts[length - 1] }
        counts[0] = counts[16]
        for symbol in 0 ..< 512 {
            let byte = lengths[symbol >> 1]
            let length = Int(symbol & 1 == 0 ? byte & 15 : byte >> 4)
            let slot = Int(counts[length])
            counts[length] &+= 1
            entries[Self.sortedBase + slot] = UInt16(truncatingIfNeeded: length + symbol << 4)
        }
        var remaining = Int(counts[15])
        guard remaining > 0 else { return false }

        for index in 0 ..< Self.rootCount { entries[index] = 0 }
        var nextSecondary = 0x400
        var codeTop: UInt32 = 0x8000
        // Assign 15-bit-aligned code ranges from the top down, longest codes first.
        repeat {
            remaining -= 1
            let entry = UInt32(entries[Self.sortedBase + remaining])
            let length = entry & 15
            let codeStart = codeTop &+ (UInt32.max &<< (length ^ 15))
            guard Int32(bitPattern: codeStart) >= 0 else { return false }
            let rootIndex = Int32(bitPattern: codeStart) >> 5
            if length <= 10 {
                let rootEnd = Int32(bitPattern: codeTop >> 5)
                var index = rootIndex
                while index < rootEnd {
                    guard store(entry, at: Int(index)) else { return false }
                    index += 1
                }
            } else {
                var pointer = UInt32(entries[Int(rootIndex)])
                if pointer == 0 {
                    pointer = length | UInt32(truncatingIfNeeded: nextSecondary << 4)
                    entries[Int(rootIndex)] = UInt16(truncatingIfNeeded: pointer)
                    nextSecondary += 1 << Int(length - 10)
                    guard nextSecondary <= Self.secondaryLimit else { return false }
                    pointer &= 0xFFFF
                }
                let maxLength = pointer & 15
                let offset = (codeStart &>> (maxLength ^ 15)) & ~(UInt32.max &<< (maxLength &- 10))
                let end = UInt64((1 as UInt32) &<< (maxLength &- length) &+ (pointer >> 4) &+ offset)
                var index = UInt64(offset) + UInt64(pointer >> 4)
                repeat {
                    guard index < UInt64(Self.entryCount), store(entry, at: Int(index)) else { return false }
                    index += 1
                } while index < end
            }
            codeTop = codeStart
        } while remaining > 0
        return codeTop == 0
    }

    private func store(_ entry: UInt32, at index: Int) -> Bool {
        guard index < Self.entryCount else { return false }
        entries[index] = UInt16(truncatingIfNeeded: entry)
        return true
    }

    /// The entry for the code at the top of `bits`, or `nil` for an index
    /// outside the table (unreachable for codes `build` accepts).
    func lookup(_ bits: UInt32) -> UInt32? {
        let entry = UInt32(entries[Int(bits >> 22)])
        guard entry >= 0x4000 else { return entry }
        let index = Int(((bits << 10) &>> (42 &- (entry & 15))) &+ (entry >> 4))
        guard index < Self.entryCount else { return nil }
        return UInt32(entries[index])
    }
}

/// Block-by-block decoding state. Every method returns `nil` for an error.
private struct StreamDecoder {
    let input: UnsafeBufferPointer<UInt8>
    let output: UnsafeMutableBufferPointer<UInt8>
    let table: DecodingTable
    var inputPosition = 0
    var outputPosition = 0

    init(input: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>, table: DecodingTable) {
        self.input = input
        self.output = output
        self.table = table
    }

    private func word(at position: Int) -> UInt32 {
        UInt32(input[position]) | UInt32(input[position + 1]) << 8
    }

    /// Pulls one 16-bit word into `bits` once `available` has gone negative.
    private mutating func refill(_ bits: inout UInt32, available: inout Int32) -> Bool {
        guard available < 0 else { return true }
        guard inputPosition + 2 <= input.count else { return false }
        bits |= word(at: inputPosition) &<< UInt32(bitPattern: -available)
        available += 16
        inputPosition += 2
        return true
    }

    /// Reads the extended match length that follows a length nibble of 15.
    private mutating func extendedLength() -> Int? {
        guard inputPosition < input.count else { return nil }
        let byte = Int(input[inputPosition])
        if byte != 0xFF {
            inputPosition += 1
            return byte + 15
        }
        guard inputPosition + 3 <= input.count else { return nil }
        var length = Int(word(at: inputPosition + 1))
        var next = inputPosition + 3
        if length == 0 {
            guard inputPosition + 7 <= input.count else { return nil }
            length = Int(word(at: next)) | Int(word(at: next + 2)) << 16
            next = inputPosition + 7
        }
        guard length >= 15 else { return nil }
        inputPosition = next
        return length
    }

    mutating func run() -> Int? {
        while true {
            let header = inputPosition + 256
            guard header <= input.count else {
                return outputPosition == output.count ? outputPosition : 0
            }
            guard table.build(lengths: input.baseAddress! + inputPosition) else { return nil }
            guard inputPosition + 0x104 <= input.count else { return nil }
            var bits = word(at: header) << 16 | word(at: header + 2)
            inputPosition += 0x104
            var available: Int32 = 16
            let blockEnd = min(outputPosition + 0x10000, output.count)

            while outputPosition < blockEnd {
                guard let entry = table.lookup(bits) else { return nil }
                let codeLength = entry & 15
                var rest = bits &<< codeLength
                available -= Int32(codeLength)
                guard refill(&rest, available: &available) else { return nil }
                let symbol = entry >> 4
                if entry <= 0xFFF {
                    output[outputPosition] = UInt8(truncatingIfNeeded: symbol)
                    outputPosition += 1
                    bits = rest
                    continue
                }
                if symbol == 0x100, inputPosition == input.count { return outputPosition }
                var length = Int(symbol & 15)
                if length == 15 {
                    guard let extended = extendedLength() else { return nil }
                    length = extended
                }
                let distanceBits = (entry >> 8) & 15
                bits = rest &<< distanceBits
                available -= Int32(distanceBits)
                guard refill(&bits, available: &available) else { return nil }
                let distance = Int(((rest >> 16) &>> (16 &- distanceBits)) | (1 as UInt32) &<< distanceBits)
                guard outputPosition >= distance else { return nil }
                let matchLength = length + 3
                guard matchLength <= output.count - outputPosition else { return nil }
                copyMatch(distance: distance, length: matchLength)
            }

            guard let next = table.lookup(bits) else { return nil }
            if next & 0xFFF0 == 0x1000, available < Int32(next & 15) {
                inputPosition += 2
                guard inputPosition <= input.count else { return nil }
            }
            if inputPosition == input.count { return outputPosition }
        }
    }

    /// Copies `length` bytes from `distance` back; overlapping copies repeat.
    private mutating func copyMatch(distance: Int, length: Int) {
        let base = output.baseAddress!
        let target = base + outputPosition
        if distance >= length {
            target.update(from: target - distance, count: length)
        } else {
            for offset in 0 ..< length { target[offset] = target[offset - distance] }
        }
        outputPosition += length
    }
}
