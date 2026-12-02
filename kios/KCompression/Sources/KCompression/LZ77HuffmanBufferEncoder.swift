/// Byte-exact port of Apple libcompression's Microsoft LZ77+Huffman buffer encoder
/// (`compression_encode_buffer` with algorithm `0xC20`, [MS-XCA] 2.1/2.2), reached through
/// `_smb_encode_buffer` → `_smb_lz77h_encode_buffer`.
///
/// For every input and every destination capacity it returns the same count and the same
/// bytes as Apple's encoder on macOS 27 arm64e.
///
/// Format summary: the input is cut into 64 KiB blocks. Each block is a 256-byte table of
/// 512 four-bit code lengths, then a stream of little-endian 16-bit words read MSB first,
/// with extended match-length bytes interleaved at the position the reader has reached.
/// Symbols 0...255 are literals; `256 + (D << 4) + L` is a match whose distance has `D`
/// extra bits and whose length is `L + 3` (`L == 15` → extended length). The final block
/// ends with symbol 256.
enum LZ77HuffmanBufferEncoder {
    /// Encodes `count` bytes at `source` into `destination`, writing no byte at or past
    /// `capacity`.
    ///
    /// - Returns: The number of bytes written, or 0 when the input is empty or the encoded
    ///   form does not fit (Apple checks a per-block size estimate before writing a block).
    static func encode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        // `_smb_encode_buffer` narrows both sizes to 32 bits after clamping.
        guard count > 0, capacity >= 0 else { return 0 }
        let limit = 0xFFFF_FFFF_FF00_0000 as UInt64
        guard UInt64(count) <= limit else { return 0 }
        let narrowedCount = Int(UInt32(truncatingIfNeeded: count))
        let narrowedCapacity = Int(UInt32(truncatingIfNeeded: min(UInt64(capacity), limit)))
        guard narrowedCount > 0 else { return 0 }
        var encoder = LZ77HuffmanBlockEncoder(
            source: source, count: narrowedCount,
            destination: destination, capacity: min(narrowedCapacity, capacity))
        defer { encoder.scratch.deallocate() }
        return encoder.encodeAll(reportedCapacity: narrowedCapacity)
    }
}

/// Apple's 172,392-byte encoder scratch, reproduced at the same offsets so that reads of
/// state left by earlier blocks behave identically. Every access is bounds-checked; an
/// out-of-range read returns 0 and an out-of-range write is dropped (Apple's encoder never
/// performs either on the inputs this was verified with).
private struct LZ77HuffmanEncoderScratch {
    static let size = 172_392
    static let hash = 0x00000       // UInt16[0x8003]: bucket h = slots h, h+1, h+2
    static let matches = 0x10006    // (UInt16 distance, UInt16 length) per match
    static let matchBitmap = 0x25560 // UInt32[0x800]: bit k set = block symbol k is a match
    static let children = 0x2755C   // (UInt16, UInt16) per internal node (index >= 0x201)
    static let codes = 0x27560      // (UInt16 code, UInt16 length) per symbol
    static let weights = 0x28560    // UInt16 per node; [512] is the leaf-queue sentinel
    static let frequencies = 0x28D60 // UInt16[512]
    static let depths = 0x29160     // UInt8 per node
    static let symbolList = 0x29560 // UInt16 sorted symbols, then the sentinel 0x200
    static let radixTemporary = 0x29962
    static let lowByteCounts = 0x29D62
    static let highByteCounts = 0x29F64

    let base: UnsafeMutableRawPointer

    init() {
        base = UnsafeMutableRawPointer.allocate(byteCount: Self.size, alignment: 16)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: Self.size)
    }

    func deallocate() { base.deallocate() }

    func zero(_ offset: Int, _ byteCount: Int) {
        guard offset >= 0, byteCount >= 0, offset + byteCount <= Self.size else { return }
        (base + offset).initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    }

    func byte(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset < Self.size else { return 0 }
        return UInt32(base.load(fromByteOffset: offset, as: UInt8.self))
    }

    func setByte(_ offset: Int, _ value: UInt32) {
        guard offset >= 0, offset < Self.size else { return }
        base.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: offset, as: UInt8.self)
    }

    func half(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 2 <= Self.size else { return 0 }
        return UInt32(base.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    func setHalf(_ offset: Int, _ value: UInt32) {
        guard offset >= 0, offset + 2 <= Self.size else { return }
        base.storeBytes(of: UInt16(truncatingIfNeeded: value), toByteOffset: offset, as: UInt16.self)
    }

    func word(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= Self.size else { return 0 }
        return base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
    }

    func setWord(_ offset: Int, _ value: UInt32) {
        guard offset >= 0, offset + 4 <= Self.size else { return }
        base.storeBytes(of: value, toByteOffset: offset, as: UInt32.self)
    }

    func weight(_ node: UInt32) -> UInt32 { half(Self.weights + 2 * Int(node)) }
    func frequency(_ symbol: UInt32) -> UInt32 { half(Self.frequencies + 2 * Int(symbol)) }
    func listed(_ index: Int) -> UInt32 { half(Self.symbolList + 2 * index) }
    func depth(_ node: UInt32) -> UInt32 { byte(Self.depths + Int(node)) }
    func isMatch(_ symbolIndex: Int) -> Bool {
        (word(Self.matchBitmap + 4 * (symbolIndex >> 5)) >> UInt32(symbolIndex & 31)) & 1 != 0
    }
}

/// One encoding call: the match finder, the Huffman builder and the bit writer.
private struct LZ77HuffmanBlockEncoder {
    let source: UnsafePointer<UInt8>
    let count: Int
    let destination: UnsafeMutablePointer<UInt8>
    /// Bytes of `destination` that may actually be written.
    let capacity: Int
    let scratch = LZ77HuffmanEncoderScratch()

    init(source: UnsafePointer<UInt8>, count: Int, destination: UnsafeMutablePointer<UInt8>, capacity: Int) {
        self.source = source
        self.count = count
        self.destination = destination
        self.capacity = capacity
    }

    /// Multiplicative hash of the three bytes at `position` into 15 bits.
    @inline(__always)
    private func hash(at position: Int) -> Int {
        let bytes = UnsafeRawPointer(source + position).loadUnaligned(as: UInt32.self) & 0xFF_FFFF
        return Int((bytes &* 0x9E37_79B1) >> 17)
    }

    @inline(__always)
    private func load64(_ position: Int) -> UInt64 {
        UnsafeRawPointer(source + position).loadUnaligned(as: UInt64.self)
    }

    /// Number of equal bytes at `position` and `candidate`, compared 8 at a time and
    /// capped once `position + length` reaches `limit` (always a multiple of 8 then).
    @inline(__always)
    private func matchLength(at position: Int, candidate: Int, limit: Int) -> UInt32 {
        guard position < limit, candidate >= 0, candidate < position else { return 0 }
        var offset = 0
        while true {
            let difference = load64(position + offset) ^ load64(candidate + offset)
            if difference != 0 { return UInt32(offset + difference.trailingZeroBitCount >> 3) }
            offset += 8
            if position + offset >= limit { return UInt32(offset) }
        }
    }

    mutating func encodeAll(reportedCapacity: Int) -> Int {
        scratch.zero(LZ77HuffmanEncoderScratch.hash, 0x10006)
        var input = 0
        var output = 0
        while input < count {
            let blockStart = input
            let blockEnd = min(input + 0x10000, count)
            let symbolCount = findMatches(blockStart: blockStart, blockEnd: blockEnd)
            input = blockEnd
            guard let written = encodeBlock(
                blockStart: blockStart, blockEnd: blockEnd, symbolCount: symbolCount,
                output: output, remaining: reportedCapacity - output)
            else { return 0 }
            output += written
        }
        return output
    }

    /// Greedy parse of one block. Records matches in scratch and returns the symbol count.
    ///
    /// The first byte of a block is always a literal and is never hashed. Each other
    /// position with 4 readable bytes is shifted into its 3-slot hash bucket; the longest
    /// candidate wins (earliest slot on ties). Slots hold 16-bit positions, rebuilt
    /// relative to the current 64 KiB window. A match needs length ≥ 4, or 3 with a
    /// distance below 256. Positions inside a match are hashed but not searched.
    private func findMatches(blockStart: Int, blockEnd: Int) -> Int {
        scratch.zero(LZ77HuffmanEncoderScratch.matchBitmap, 0x2000)
        let compareLimit = max(blockEnd - 8, 0)
        var symbolIndex = 1
        var matchCount = 0
        var position = blockStart + 1
        while position < blockEnd {
            defer { symbolIndex += 1 }
            guard position + 4 <= count else { position += 1; continue }
            let slot = LZ77HuffmanEncoderScratch.hash + 2 * hash(at: position)
            let window = position & ~0xFFFF
            var carry = position
            var best: UInt32 = 2
            var bestCandidate = 0
            for way in 0..<3 {
                let old = Int(scratch.half(slot + 2 * way))
                scratch.setHalf(slot + 2 * way, UInt32(truncatingIfNeeded: carry))
                carry = window | old
                guard carry != position else { continue }
                let candidate = carry > position ? carry - 0x10000 : carry
                let length = matchLength(at: position, candidate: candidate, limit: compareLimit)
                if best < length { bestCandidate = candidate }
                best = max(best, length)
            }
            let distance = position - bestCandidate
            guard best >= 4 || (best == 3 && distance < 0x100) else { position += 1; continue }

            let bitmapWord = LZ77HuffmanEncoderScratch.matchBitmap + 4 * (symbolIndex >> 5)
            scratch.setWord(bitmapWord, scratch.word(bitmapWord) | 1 << UInt32(symbolIndex & 31))
            let record = LZ77HuffmanEncoderScratch.matches + 4 * matchCount
            scratch.setHalf(record, UInt32(truncatingIfNeeded: distance))
            scratch.setHalf(record + 2, best)
            matchCount += 1
            let matchEnd = position + Int(best)
            for inner in (position + 1)..<matchEnd where inner + 4 <= count {
                let innerSlot = LZ77HuffmanEncoderScratch.hash + 2 * hash(at: inner)
                let shifted = scratch.word(innerSlot)
                scratch.setHalf(innerSlot, UInt32(truncatingIfNeeded: inner))
                scratch.setHalf(innerSlot + 2, shifted & 0xFFFF)
                scratch.setHalf(innerSlot + 4, shifted >> 16)
            }
            position = matchEnd
        }
        return symbolIndex
    }

    /// Distance bit count `D` and the match symbol for a recorded match.
    @inline(__always)
    fileprivate static func matchSymbol(distance: UInt32, length: UInt32) -> (symbol: UInt32, distanceBits: UInt32) {
        let distanceBits = 31 &- UInt32(distance.leadingZeroBitCount)
        let lengthNibble = min(length &- 3, 15)
        return ((lengthNibble | distanceBits << 4) &+ 0x100, distanceBits)
    }

    /// Builds the block's code, checks the size estimate against `remaining`, and writes the
    /// block at `output`. Returns the block's byte count, or `nil` when it does not fit.
    private func encodeBlock(blockStart: Int, blockEnd: Int, symbolCount: Int, output: Int, remaining: Int) -> Int? {
        let estimateBits = countFrequencies(blockStart: blockStart, symbolCount: symbolCount)
        let usedSymbols = sortUsedSymbols()
        buildCodeLengths(usedSymbols: usedSymbols)
        let codeBits = assignCanonicalCodes(usedSymbols: usedSymbols)
        guard UInt64(remaining) >= (codeBits &+ estimateBits) >> 3 else { return nil }
        return writeBlock(blockStart: blockStart, isLast: blockEnd == count, symbolCount: symbolCount, output: output)
    }

    /// Counts symbol frequencies (16-bit, wrapping) and returns Apple's size-estimate bits
    /// other than the Huffman codes: 0x880, plus distance bits, plus 8 or 24 bits per
    /// extended length. Symbol 256 is given frequency 1 when unused.
    private func countFrequencies(blockStart: Int, symbolCount: Int) -> UInt64 {
        scratch.zero(LZ77HuffmanEncoderScratch.frequencies, 0x400)
        var estimate: UInt64 = 0x880
        var literalOffset = blockStart
        var matchIndex = 0
        for index in 0..<symbolCount {
            let symbol: UInt32
            if scratch.isMatch(index) {
                let record = LZ77HuffmanEncoderScratch.matches + 4 * matchIndex
                let distance = scratch.half(record), length = scratch.half(record + 2)
                matchIndex += 1
                let match = Self.matchSymbol(distance: distance, length: length)
                symbol = match.symbol
                literalOffset += Int(length)
                estimate &+= UInt64(match.distanceBits)
                if length >= 0x12 { estimate &+= length > 0x110 ? 24 : 8 }
            } else {
                symbol = UInt32(source[literalOffset])
                literalOffset += 1
            }
            let slot = LZ77HuffmanEncoderScratch.frequencies + 2 * Int(symbol & 0xFFFF)
            scratch.setHalf(slot, scratch.half(slot) &+ 1)
        }
        if scratch.frequency(256) == 0 { scratch.setHalf(LZ77HuffmanEncoderScratch.frequencies + 0x200, 1) }
        return estimate
    }

    /// Lists the used symbols by ascending frequency, ties by symbol (a stable two-pass
    /// radix sort on the low then high frequency byte). Returns how many there are.
    private func sortUsedSymbols() -> Int {
        scratch.zero(LZ77HuffmanEncoderScratch.lowByteCounts, 0x404)
        var used = 0
        for symbol in UInt32(0)..<0x200 {
            let frequency = scratch.frequency(symbol)
            guard frequency != 0 else { continue }
            let low = LZ77HuffmanEncoderScratch.lowByteCounts + 2 * Int((frequency & 0xFF) + 1)
            let high = LZ77HuffmanEncoderScratch.highByteCounts + 2 * Int((frequency >> 8) + 1)
            scratch.setHalf(low, scratch.half(low) &+ 1)
            scratch.setHalf(high, scratch.half(high) &+ 1)
            scratch.setHalf(LZ77HuffmanEncoderScratch.symbolList + 2 * used, symbol)
            used += 1
        }
        for key in 1..<256 {
            for counts in [LZ77HuffmanEncoderScratch.lowByteCounts, LZ77HuffmanEncoderScratch.highByteCounts] {
                scratch.setHalf(counts + 2 * key, scratch.half(counts + 2 * key) &+ scratch.half(counts + 2 * (key - 1)))
            }
        }
        let passes = [
            (from: LZ77HuffmanEncoderScratch.symbolList, to: LZ77HuffmanEncoderScratch.radixTemporary, counts: LZ77HuffmanEncoderScratch.lowByteCounts, byte: 0),
            (from: LZ77HuffmanEncoderScratch.radixTemporary, to: LZ77HuffmanEncoderScratch.symbolList, counts: LZ77HuffmanEncoderScratch.highByteCounts, byte: 1),
        ]
        for pass in passes {
            for index in 0..<used {
                let symbol = scratch.half(pass.from + 2 * index)
                let key = Int(scratch.byte(LZ77HuffmanEncoderScratch.frequencies + 2 * Int(symbol) + pass.byte))
                let place = scratch.half(pass.counts + 2 * key)
                scratch.setHalf(pass.counts + 2 * key, place &+ 1)
                scratch.setHalf(pass.to + 2 * Int(place), symbol)
            }
        }
        return used
    }

    /// Two-queue Huffman construction (leaf preferred on equal weights, 16-bit wrapping
    /// weights). While any code would exceed 15 bits, every symbol weight `w` becomes
    /// `w - w / 2` and the tree is rebuilt. Leaves the code lengths in the depth bytes.
    private func buildCodeLengths(usedSymbols: Int) {
        let base = scratch.base
        (base + LZ77HuffmanEncoderScratch.weights).copyMemory(from: base + LZ77HuffmanEncoderScratch.frequencies, byteCount: 0x400)
        scratch.setHalf(LZ77HuffmanEncoderScratch.weights + 0x400, 0xFFFF)
        scratch.setHalf(LZ77HuffmanEncoderScratch.symbolList + 2 * usedSymbols, 0x200)
        let root = UInt32(usedSymbols + 0x1FF)
        guard usedSymbols > 1 else {
            scratch.zero(LZ77HuffmanEncoderScratch.depths, 0x200)
            scratch.setByte(LZ77HuffmanEncoderScratch.depths + Int(root), 0)
            return
        }
        let end = UInt32(usedSymbols + 0x200)
        while true {
            var leaf = 0
            var queued: UInt32 = 0x201
            for node in UInt32(0x201)..<end {
                scratch.setHalf(LZ77HuffmanEncoderScratch.weights + 2 * Int(node), 0xFFFF)
                var picks: (UInt32, UInt32) = (0, 0)
                for pick in 0..<2 {
                    let candidate = scratch.listed(leaf)
                    let chosen: UInt32
                    if scratch.weight(candidate) > scratch.weight(queued) {
                        chosen = queued
                        queued += 1
                    } else {
                        chosen = candidate
                        leaf += 1
                    }
                    if pick == 0 { picks.0 = chosen } else { picks.1 = chosen }
                }
                scratch.setHalf(LZ77HuffmanEncoderScratch.weights + 2 * Int(node), scratch.weight(picks.0) &+ scratch.weight(picks.1))
                scratch.setHalf(LZ77HuffmanEncoderScratch.children + 4 * Int(node), picks.0)
                scratch.setHalf(LZ77HuffmanEncoderScratch.children + 4 * Int(node) + 2, picks.1)
            }

            scratch.zero(LZ77HuffmanEncoderScratch.depths, 0x200)
            scratch.setByte(LZ77HuffmanEncoderScratch.depths + Int(root), 0)
            var depthMask: UInt32 = 0
            for node in stride(from: Int(root), through: 0x201, by: -1) {
                let depth = scratch.depth(UInt32(node))
                depthMask |= 2 << (depth & 31)
                let first = scratch.half(LZ77HuffmanEncoderScratch.children + 4 * node)
                scratch.setByte(LZ77HuffmanEncoderScratch.depths + Int(first), depth &+ 1)
                let second = scratch.half(LZ77HuffmanEncoderScratch.children + 4 * node + 2)
                scratch.setByte(LZ77HuffmanEncoderScratch.depths + Int(second), scratch.depth(UInt32(node)) &+ 1)
            }
            if depthMask < 0x10000 { return }
            for symbol in 0..<0x200 {
                let weight = scratch.weight(UInt32(symbol))
                scratch.setHalf(LZ77HuffmanEncoderScratch.weights + 2 * symbol, weight - weight >> 1)
            }
        }
    }

    /// Sorts all symbols by (code length, symbol), zero lengths last, assigns MSB-first
    /// canonical codes to the used ones, and returns the Huffman part of the size estimate
    /// (accumulated per length in 16-bit, wrapping, as Apple does).
    private func assignCanonicalCodes(usedSymbols: Int) -> UInt64 {
        var frequencyByLength = [UInt16](repeating: 0, count: 16)
        var starts = [UInt16](repeating: 0, count: 17)
        for symbol in UInt32(0)..<0x200 {
            let length = Int(scratch.depth(symbol))
            if length < 16 { frequencyByLength[length] &+= UInt16(truncatingIfNeeded: scratch.frequency(symbol)) }
            if length + 1 < 17 { starts[length + 1] &+= 1 }
        }
        var bits: UInt64 = 0
        for length in 1..<16 { bits &+= UInt64(length) &* UInt64(frequencyByLength[length]) }
        starts[1] = 0
        var running: UInt16 = 0
        for length in 2...16 {
            running &+= starts[length]
            starts[length] = running
        }
        starts[0] = starts[16]
        for symbol in UInt32(0)..<0x200 {
            let depth = Int(scratch.depth(symbol))
            let length = depth < 17 ? depth : 0
            scratch.setHalf(LZ77HuffmanEncoderScratch.symbolList + 2 * Int(starts[length]), symbol)
            starts[length] &+= 1
        }
        var next: UInt32 = 0
        for index in 0..<usedSymbols {
            let symbol = scratch.listed(index)
            let length = scratch.depth(symbol)
            let shift = (15 &- length) & 31
            scratch.setHalf(LZ77HuffmanEncoderScratch.codes + 4 * Int(symbol), (next & 0xFFFF) >> shift)
            scratch.setHalf(LZ77HuffmanEncoderScratch.codes + 4 * Int(symbol) + 2, length)
            next = (1 << shift) &+ (next & 0xFFFF)
        }
        return bits
    }

    /// Writes the nibble table and the bit stream of one block at `output`; returns its size.
    private func writeBlock(blockStart: Int, isLast: Bool, symbolCount: Int, output: Int) -> Int {
        for index in 0..<256 {
            let packed = scratch.byte(LZ77HuffmanEncoderScratch.depths + 2 * index) | scratch.byte(LZ77HuffmanEncoderScratch.depths + 2 * index + 1) << 4
            store8(output + index, packed)
        }
        var writer = LZ77HuffmanBitWriter(encoder: self, blockOutput: output)
        var literalOffset = blockStart
        var matchIndex = 0
        for index in 0..<symbolCount {
            if scratch.isMatch(index) {
                let record = LZ77HuffmanEncoderScratch.matches + 4 * matchIndex
                let distance = scratch.half(record), length = scratch.half(record + 2)
                matchIndex += 1
                writer.writeMatch(distance: distance, length: length)
                literalOffset += Int(length)
            } else {
                writer.writeSymbol(UInt32(source[literalOffset]))
                literalOffset += 1
            }
        }
        if isLast { writer.writeSymbol(256) }
        return writer.finish()
    }

    /// Stores one byte if it lies inside the writable capacity.
    @inline(__always)
    func store8(_ offset: Int, _ value: UInt32) {
        guard offset >= 0, offset < capacity else { return }
        destination[offset] = UInt8(truncatingIfNeeded: value)
    }

    @inline(__always)
    func store16(_ offset: Int, _ value: UInt32) {
        store8(offset, value)
        store8(offset + 1, value >> 8)
    }

    func code(for symbol: UInt32) -> (code: UInt32, length: UInt32) {
        let entry = LZ77HuffmanEncoderScratch.codes + 4 * Int(symbol)
        return (scratch.half(entry), scratch.half(entry + 2))
    }
}

/// Apple's bit writer: a 32-bit accumulator with `free` spare bits in its low 16, two
/// reserved word slots (the next two 16-bit words of the stream) and a byte cursor where
/// extended lengths and later words go.
private struct LZ77HuffmanBitWriter {
    let encoder: LZ77HuffmanBlockEncoder
    let blockOutput: Int
    var pendingWord = 0x100
    var nextWord = 0x102
    var cursor = 0x104
    var accumulator: UInt32 = 0
    var free: Int32 = 16

    init(encoder: LZ77HuffmanBlockEncoder, blockOutput: Int) {
        self.encoder = encoder
        self.blockOutput = blockOutput
    }

    private mutating func flush(_ word: UInt32) {
        encoder.store16(blockOutput + pendingWord, word)
        pendingWord = nextWord
        nextWord = cursor
        cursor += 2
    }

    mutating func writeSymbol(_ symbol: UInt32) {
        let (code, length) = encoder.code(for: symbol)
        let left = free - Int32(length)
        if left >= 0 {
            accumulator = accumulator << (length & 31) &+ code
            free = left
        } else {
            flush((code >> ((length &- UInt32(free)) & 31)) &+ accumulator << (UInt32(free) & 31))
            free = left + 16
            accumulator = code
        }
    }

    mutating func writeMatch(distance: UInt32, length: UInt32) {
        let leadingZeros = UInt32(distance.leadingZeroBitCount)
        let (symbol, distanceBits) = LZ77HuffmanBlockEncoder.matchSymbol(distance: distance, length: length)
        let (code, codeLength) = encoder.code(for: symbol)
        var withCode: UInt32
        let overflow = Int32(codeLength) - free
        if overflow <= 0 {
            withCode = accumulator << (codeLength & 31) &+ code
        } else {
            flush((code >> (UInt32(overflow) & 31)) &+ accumulator << (UInt32(free) & 31))
            free += 16
            withCode = code
        }
        if length >= 0x12 {
            if length <= 0x110 {
                encoder.store8(blockOutput + cursor, length - 0x12)
                cursor += 1
            } else {
                // Apple stores 4 bytes (0xFF, u16 length - 3, 0) and advances 3.
                let value = 0xFF | (length &- 3) << 8
                for byte in 0..<4 { encoder.store8(blockOutput + cursor + byte, value >> UInt32(8 * byte)) }
                cursor += 3
            }
        }
        let extra = distance &- (0x8000_0000 >> leadingZeros)
        let afterCode = free - Int32(codeLength)
        let afterDistance = afterCode - Int32(distanceBits)
        if afterDistance >= 0 {
            accumulator = (withCode & 0xFFFF) << (distanceBits & 31) &+ extra
            free = afterDistance
        } else {
            flush(withCode << (UInt32(afterCode) & 31) &+ extra >> ((distanceBits &- UInt32(afterCode)) & 31))
            free = Int32(leadingZeros) + afterCode - 15
            withCode = extra
            accumulator = withCode
        }
    }

    /// Stores the accumulator into the pending slot, zero into the next slot, and returns
    /// the block's byte count.
    mutating func finish() -> Int {
        encoder.store16(blockOutput + pendingWord, accumulator << (UInt32(free) & 31))
        encoder.store16(blockOutput + nextWord, 0)
        return cursor
    }
}
