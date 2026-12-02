/// A byte-exact port of libcompression's in-house `.xz` decoder
/// (`_lzma_xz_buffer_decode`, macOS 27), the fast path that
/// `compression_decode_buffer` tries first for `COMPRESSION_LZMA` (0x306).
///
/// Apple's dispatcher calls this decoder first and, only when it returns 0,
/// decodes the same input again with liblzma (`lzma_stream_buffer_decode`).
/// `decode` returns 0 in exactly the cases where Apple's function does, so a
/// caller reproduces `compression_decode_buffer` by running its liblzma port
/// (`XZStreamDecoder`) whenever this returns 0.
///
/// ## Format accepted
///
/// One `.xz` stream at the start of the buffer; anything after its footer is
/// ignored. The decoder is deliberately narrow:
///
/// - Stream header: magic `FD 37 7A 58 5A 00`, flags byte 0 equal to 0,
///   check type 0 (none), 1 (CRC32), 4 (CRC64) or 10 (SHA-256), and a valid
///   CRC32. The input must be at least 13 bytes.
/// - Each block header must have a valid CRC32, no reserved flag bits, exactly
///   one filter, LZMA2 (id 0x21) with a one-byte property that is at most 40.
///   The optional compressed/uncompressed sizes must parse but are ignored, as
///   are the header padding bytes and the dictionary size. Varints are at most
///   nine bytes and a 0x00 continuation byte is an error. The header fields
///   may extend into the header CRC and one byte past the header.
/// - Block data is LZMA2. Its padding and the block check are skipped, not
///   verified. The block must produce at least one byte.
/// - The index records are parsed for syntax only (their values and the
///   padding are not checked); the index CRC32 must match. The footer must
///   repeat the stream flags, end with `YZ` and have a valid CRC32; its
///   backward size is not checked.
///
/// ## LZMA2 rules
///
/// - Control 0x00 ends the block; 0x01 and 0x02 are stored chunks (no
///   distinction between them); 0x03...0x7F fail; 0x80...0xFF are LZMA chunks
///   whose two-bit reset mode is honoured for the state and properties only:
///   the dictionary is always the block's output so far.
/// - Properties (modes 2 and 3) must be at most 224 with `lc + lp <= 4`. An
///   LZMA chunk before any state reset fails.
/// - A chunk's unpacked size must fit in the destination; its packed size only
///   locates the next chunk and must fit in the input. The range decoder reads
///   from the chunk start up to the end of the whole input, feeding zero bytes
///   once the input runs out.
/// - A chunk fails if its first range-coder byte is not 0, if the initial code
///   is `0xFFFF_FFFF`, if a match distance reaches before the block start
///   (including the end-of-payload marker), if a repeat match appears at the
///   block start, if a match crosses the chunk end, or if the range-coder code
///   is not 0 once the chunk is complete.
///
/// Any failure anywhere returns 0, including a destination that is too small.
enum XZBufferDecoder {
    /// Decodes the `.xz` stream at `source` into `destination`.
    ///
    /// - Returns: The number of bytes written, or 0 where Apple's in-house
    ///   decoder returns 0 (invalid, unsupported or truncated input, or a
    ///   destination that is too small).
    static func decode(
        _ source: UnsafePointer<UInt8>, count: Int,
        into destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) -> Int {
        guard count >= 13, capacity >= 0 else { return 0 }
        let input = UnsafeBufferPointer(start: source, count: count)
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: Probabilities.count) { probabilities in
            var stream = StreamDecoder(
                input: input,
                output: UnsafeMutableBufferPointer(start: destination, count: capacity),
                probabilities: probabilities.baseAddress!)
            return stream.decode() ?? 0
        }
    }
}

// MARK: - .xz container

/// Walks the stream header, the block headers, the index and the footer.
private struct StreamDecoder {
    let input: UnsafeBufferPointer<UInt8>
    let output: UnsafeMutableBufferPointer<UInt8>
    let probabilities: UnsafeMutablePointer<UInt16>

    /// Returns the decoded size, or `nil` on any failure.
    mutating func decode() -> Int? {
        let size = input.count
        guard readUInt32(at: 0) == 0x587A_37FD, readUInt16(at: 4) == 0x005A,
              readUInt32(at: 8) == crc32(from: 6, count: 2),
              input[6] == 0, input[7] <= 15
        else { return nil }
        let checkSize: Int
        switch input[7] {
        case 0: checkSize = 0
        case 1: checkSize = 4
        case 4: checkSize = 8
        case 10: checkSize = 32
        default: return nil
        }

        var total = 0
        var position = 12
        while input[position] != 0 {
            let headerWords = Int(input[position])
            let headerSize = headerWords * 4 + 4
            let fieldLimit = position + headerSize + 1
            guard fieldLimit <= size,
                  readUInt32(at: position + headerWords * 4) == crc32(from: position, count: headerWords * 4)
            else { return nil }
            let flags = input[position + 1]
            guard flags & 0x3F == 0 else { return nil }
            var cursor = position + 2
            if flags & 0x40 != 0 { guard readVarint(&cursor, limit: fieldLimit) != nil else { return nil } }
            if flags & 0x80 != 0 { guard readVarint(&cursor, limit: fieldLimit) != nil else { return nil } }
            guard readVarint(&cursor, limit: fieldLimit) == 0x21,
                  readVarint(&cursor, limit: fieldLimit) == 1,
                  cursor < fieldLimit, input[cursor] <= 40
            else { return nil }

            let dataStart = position + headerSize
            var block = LZMA2BlockDecoder(
                input: UnsafeBufferPointer(rebasing: input[dataStart...]),
                output: UnsafeMutableBufferPointer(rebasing: output[total...]),
                probabilities: probabilities)
            guard let (produced, consumed) = block.decode(), produced > 0 else { return nil }
            total += produced
            position = dataStart + checkSize + ((consumed + 3) & ~3)
            guard position < size else { return nil }
        }

        // Index: indicator, record count, records, padding, CRC32.
        var cursor = position + 1
        guard var records = readVarint(&cursor, limit: size) else { return nil }
        while records > 0 {
            guard readVarint(&cursor, limit: size) != nil, readVarint(&cursor, limit: size) != nil else { return nil }
            records -= 1
        }
        let indexSize = (cursor - position + 3) & ~3
        guard indexSize + 4 <= size - position,
              readUInt32(at: position + indexSize) == crc32(from: position, count: indexSize)
        else { return nil }

        // Footer: CRC32, backward size (unchecked), stream flags, "YZ".
        let footer = position + indexSize + 4
        guard footer + 12 <= size,
              readUInt16(at: footer + 8) == readUInt16(at: 6),
              readUInt16(at: footer + 10) == 0x5A59,
              readUInt32(at: footer) == crc32(from: footer + 4, count: 6)
        else { return nil }
        return total
    }

    /// `_xz_read_multi_byte`: a little-endian base-128 integer of at most nine
    /// bytes that ends before `limit`; a 0x00 continuation byte fails.
    /// Advances `cursor` only on success.
    func readVarint(_ cursor: inout Int, limit: Int) -> UInt64? {
        let start = cursor
        guard start < limit else { return nil }
        let stop = min(start + 9, limit)
        var value = UInt64(input[start] & 0x7F)
        guard input[start] & 0x80 != 0 else {
            cursor = start + 1
            return value
        }
        var shift: UInt64 = 7
        for index in (start + 1)..<stop {
            let byte = input[index]
            guard byte != 0 else { return nil }
            value |= UInt64(byte & 0x7F) &<< shift
            if byte & 0x80 == 0 {
                cursor = index + 1
                return value
            }
            shift += 7
        }
        return nil
    }

    func readUInt16(at offset: Int) -> UInt16 {
        UInt16(input[offset]) | UInt16(input[offset + 1]) << 8
    }

    func readUInt32(at offset: Int) -> UInt32 {
        UInt32(input[offset]) | UInt32(input[offset + 1]) << 8
            | UInt32(input[offset + 2]) << 16 | UInt32(input[offset + 3]) << 24
    }

    /// CRC-32 (IEEE, reflected). Apple's helper returns 0 for an empty range.
    func crc32(from offset: Int, count: Int) -> UInt32 {
        guard count > 0 else { return 0 }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in input[offset..<(offset + count)] {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return ~crc
    }
}

// MARK: - LZMA2

/// `_lzma2_block_decode`: the chunk loop of one block. The dictionary is the
/// block's own output, so matches never reach into earlier blocks.
private struct LZMA2BlockDecoder {
    let input: UnsafeBufferPointer<UInt8>
    let output: UnsafeMutableBufferPointer<UInt8>
    var model: LZMAModel

    init(input: UnsafeBufferPointer<UInt8>, output: UnsafeMutableBufferPointer<UInt8>,
         probabilities: UnsafeMutablePointer<UInt16>) {
        self.input = input
        self.output = output
        model = LZMAModel(probabilities: probabilities)
    }

    /// Returns the bytes produced and the input consumed through the 0x00
    /// end-of-block control byte, or `nil` on failure.
    mutating func decode() -> (produced: Int, consumed: Int)? {
        let size = input.count
        guard size > 0 else { return nil }
        var produced = 0
        var position = 0
        while true {
            let control = input[position]
            if control & 0x80 != 0 {
                guard position + 5 <= size else { return nil }
                let unpacked = (Int(control & 0x1F) << 16 | Int(input[position + 1]) << 8 | Int(input[position + 2])) + 1
                let packed = (Int(input[position + 3]) << 8 | Int(input[position + 4])) + 1
                var dataStart = position + 5
                let resetMode = (control >> 5) & 3
                if resetMode >= 2 {
                    guard dataStart < size, model.setProperties(input[dataStart]) else { return nil }
                    dataStart += 1
                }
                if resetMode != 0 { model.reset() }
                let nextPosition = dataStart + packed
                let end = produced + unpacked
                guard nextPosition <= size, end <= output.count,
                      model.decodeChunk(output: output, from: produced, to: end,
                                        input: UnsafeBufferPointer(rebasing: input[dataStart...]))
                else { return nil }
                produced = end
                position = nextPosition
            } else if control == 0 {
                return (produced, position + 1)
            } else {
                guard control <= 2, position + 3 <= size else { return nil }
                let stored = (Int(input[position + 1]) << 8 | Int(input[position + 2])) + 1
                let nextPosition = position + 3 + stored
                guard nextPosition <= size, produced + stored <= output.count else { return nil }
                _ = UnsafeMutableBufferPointer(rebasing: output[produced..<(produced + stored)])
                    .update(fromContentsOf: input[(position + 3)..<nextPosition])
                produced += stored
                position = nextPosition
            }
            guard position < size else { return nil }
        }
    }
}

// MARK: - LZMA

/// Offsets into the probability array (standard LZMA contexts; the layout
/// differs from Apple's but every context is distinct, which is all that
/// matters).
private enum Probabilities {
    static let isMatch = 0                        // [state][posState]
    static let isRep = isMatch + 12 * 16          // [state]
    static let isRep0 = isRep + 12
    static let isRep1 = isRep0 + 12
    static let isRep2 = isRep1 + 12
    static let isRep0Long = isRep2 + 12           // [state][posState]
    static let slot = isRep0Long + 12 * 16        // [lenState][64]
    static let special = slot + 4 * 64            // indexed by distance base + node
    static let align = special + 128
    static let matchLength = align + 16
    static let lengthSize = 2 + 16 * 8 + 16 * 8 + 256
    static let repLength = matchLength + lengthSize
    static let literal = repLength + lengthSize   // [16][0x300]
    static let count = literal + 16 * 0x300
}

/// The state that persists across the LZMA chunks of one block.
private struct LZMAModel {
    let probabilities: UnsafeMutablePointer<UInt16>
    var reps: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
    var state = 0
    var literalContextBits = 0
    var literalPositionMask: UInt32 = 0
    var positionMask: UInt32 = 0
    /// Apple keeps a null probability pointer until the first state reset.
    var hasModel = false

    init(probabilities: UnsafeMutablePointer<UInt16>) {
        self.probabilities = probabilities
    }

    /// Applies an LZMA2 properties byte; fails when it is above 224 or
    /// `lc + lp > 4`.
    mutating func setProperties(_ byte: UInt8) -> Bool {
        guard byte <= 224 else { return false }
        let lc = Int(byte % 9), lp = Int(byte / 9 % 5), pb = Int(byte / 45)
        literalContextBits = lc
        literalPositionMask = (1 << lp) - 1
        positionMask = (1 << pb) - 1
        return lc + lp <= 4
    }

    mutating func reset() {
        probabilities.update(repeating: 0x400, count: Probabilities.count)
        reps = (1, 1, 1, 1)
        state = 0
        hasModel = true
    }

    /// `_lzma1_chunk_decode`: decodes exactly `output[start..<end]`, with the
    /// block output before `start` as dictionary. Returns false on failure.
    mutating func decodeChunk(output: UnsafeMutableBufferPointer<UInt8>, from start: Int, to end: Int,
                              input: UnsafeBufferPointer<UInt8>) -> Bool {
        guard hasModel, var coder = RangeDecoder(input) else { return false }
        let probs = probabilities
        var state = state
        var cursor = start
        while cursor < end {
            let position = UInt32(truncatingIfNeeded: cursor)
            let posState = Int(position & positionMask)
            if coder.decodeBit(&probs[Probabilities.isMatch + state * 16 + posState]) == 0 {
                let previous = cursor > 0 ? Int(output[cursor - 1]) : 0
                let context = (Int(position & literalPositionMask) << literalContextBits)
                    + (previous >> (8 - literalContextBits))
                let literal = probs + Probabilities.literal + 0x300 * context
                var symbol = 1
                if state >= 7 {
                    // Unreachable guard: rep0 never exceeds the position.
                    guard Int(reps.0) <= cursor else { return false }
                    var matchByte = Int(output[cursor - Int(reps.0)])
                    repeat {
                        let matchBit = (matchByte >> 7) & 1
                        matchByte <<= 1
                        let bit = coder.decodeBit(&literal[((1 + matchBit) << 8) + symbol])
                        symbol = symbol << 1 | bit
                        if matchBit != bit { break }
                    } while symbol < 0x100
                }
                while symbol < 0x100 {
                    symbol = symbol << 1 | coder.decodeBit(&literal[symbol])
                }
                output[cursor] = UInt8(truncatingIfNeeded: symbol)
                cursor += 1
                state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                continue
            }

            let length: Int
            if coder.decodeBit(&probs[Probabilities.isRep + state]) == 0 {
                length = coder.decodeLength(probs + Probabilities.matchLength, posState: posState)
                let distance = coder.decodeDistance(probs, length: length)
                guard UInt64(cursor) > UInt64(distance) else { return false }
                reps = (distance &+ 1, reps.0, reps.1, reps.2)
                state = state < 7 ? 7 : 10
            } else {
                guard cursor > 0 else { return false }
                if coder.decodeBit(&probs[Probabilities.isRep0 + state]) == 0 {
                    if coder.decodeBit(&probs[Probabilities.isRep0Long + state * 16 + posState]) == 0 {
                        guard Int(reps.0) <= cursor else { return false }  // unreachable
                        output[cursor] = output[cursor - Int(reps.0)]
                        cursor += 1
                        state = state < 7 ? 9 : 11
                        continue
                    }
                } else if coder.decodeBit(&probs[Probabilities.isRep1 + state]) == 0 {
                    reps = (reps.1, reps.0, reps.2, reps.3)
                } else if coder.decodeBit(&probs[Probabilities.isRep2 + state]) == 0 {
                    reps = (reps.2, reps.0, reps.1, reps.3)
                } else {
                    reps = (reps.3, reps.0, reps.1, reps.2)
                }
                length = coder.decodeLength(probs + Probabilities.repLength, posState: posState)
                state = state < 7 ? 8 : 11
            }
            // A match may not cross the chunk end; the distance is at most the
            // position (checked when it was decoded), so the copy stays in bounds.
            let distance = Int(reps.0)
            guard end - cursor >= length, distance <= cursor else { return false }
            for index in cursor..<(cursor + length) {
                output[index] = output[index - distance]
            }
            cursor += length
        }
        guard coder.code == 0 else { return false }
        self.state = state
        return true
    }
}

/// The LZMA range decoder over the rest of the input buffer, which yields zero
/// bytes once exhausted instead of failing.
private struct RangeDecoder {
    let input: UnsafeBufferPointer<UInt8>
    var position = 5
    var range: UInt32 = 0xFFFF_FFFF
    var code: UInt32 = 0

    /// Fails when the first byte is not 0 or the initial code is all ones.
    init?(_ input: UnsafeBufferPointer<UInt8>) {
        self.input = input
        for index in 1...4 {
            code = code &<< 8 | UInt32(index < input.count ? input[index] : 0)
        }
        guard !input.isEmpty, input[0] == 0, code != 0xFFFF_FFFF else { return nil }
    }

    mutating func normalize() {
        guard range < 1 << 24 else { return }
        var byte: UInt32 = 0
        if position < input.count {
            byte = UInt32(input[position])
            position += 1
        }
        range &<<= 8
        code = code &<< 8 | byte
    }

    mutating func decodeBit(_ probability: inout UInt16) -> Int {
        normalize()
        let bound = (range >> 11) &* UInt32(probability)
        if code < bound {
            range = bound
            probability += (2048 - probability) >> 5
            return 0
        }
        range &-= bound
        code &-= bound
        probability -= probability >> 5
        return 1
    }

    mutating func decodeTree(_ probs: UnsafeMutablePointer<UInt16>, bits: Int) -> Int {
        var node = 1
        for _ in 0..<bits { node = node << 1 | decodeBit(&probs[node]) }
        return node - (1 << bits)
    }

    mutating func decodeReverseTree(_ probs: UnsafeMutablePointer<UInt16>, bits: Int) -> UInt32 {
        var node = 1
        var symbol: UInt32 = 0
        for index in 0..<bits {
            let bit = decodeBit(&probs[node])
            node = node << 1 | bit
            symbol |= UInt32(bit) << index
        }
        return symbol
    }

    /// Match length 2...273: choice, choice2, then low/mid (per position
    /// state) or high trees.
    mutating func decodeLength(_ probs: UnsafeMutablePointer<UInt16>, posState: Int) -> Int {
        if decodeBit(&probs[0]) == 0 { return 2 + decodeTree(probs + 2 + posState * 8, bits: 3) }
        if decodeBit(&probs[1]) == 0 { return 10 + decodeTree(probs + 2 + 128 + posState * 8, bits: 3) }
        return 18 + decodeTree(probs + 2 + 256, bits: 8)
    }

    /// Zero-based match distance (0xFFFF_FFFF is the end marker).
    mutating func decodeDistance(_ probs: UnsafeMutablePointer<UInt16>, length: Int) -> UInt32 {
        let lengthState = min(length, 5) - 2
        let slot = decodeTree(probs + Probabilities.slot + lengthState * 64, bits: 6)
        guard slot >= 4 else { return UInt32(slot) }
        let bits = (slot >> 1) - 1
        var distance = UInt32(2 | slot & 1) << bits
        if slot < 14 {
            return distance + decodeReverseTree(probs + Probabilities.special + Int(distance), bits: bits)
        }
        var direct: UInt32 = 0
        for _ in 0..<(bits - 4) {
            normalize()
            range >>= 1
            let bit: UInt32 = code >= range ? 1 : 0
            if bit == 1 { code &-= range }
            direct = direct << 1 | bit
        }
        distance &+= direct << 4
        return distance &+ decodeReverseTree(probs + Probabilities.align, bits: 4)
    }
}
