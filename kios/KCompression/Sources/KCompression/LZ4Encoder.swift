/// The platform's LZ4 encoders, byte for byte: raw LZ4 sequences
/// (algorithm 0x101) and the `bv41` / `bv4-` / `bv4$` frame (0x100).
enum LZ4Encoder {
    /// Raw input is cut into runs of at most 0x7ffff000 bytes, each with a
    /// fresh hash table and positions relative to its start; only the last
    /// run emits its trailing literals (the others leave them to the next
    /// run, failing when 64 KiB or more are left over). Empty input encodes
    /// to nothing.
    static func encodeRaw(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        let runLimit = 0x7fff_f000
        var encoded = [UInt8]()
        var start = 0
        var remaining = source.count
        while remaining > 0 {
            var encoder = LZ4SequenceEncoder()
            let count = min(remaining, runLimit)
            let isLast = remaining <= runLimit
            let before = encoded.count
            let consumed = encoder.encode(
                source, base: start, start: start, count: count, appendingTo: &encoded,
                capacity: output.count - before, emitsFinalLiterals: isLast)
            if isLast, consumed < count { return 0 }
            if !isLast, (count - consumed) >> 16 != 0 { return 0 }
            start += consumed
            remaining -= consumed
        }
        guard encoded.count <= output.count, let base = output.baseAddress else { return 0 }
        base.update(from: encoded, count: encoded.count)
        return encoded.count
    }

    /// The frame codes 64 KiB blocks with one hash table whose positions
    /// count from the start of the input, so matches reach into earlier
    /// blocks. A block is kept compressed (`bv41`, its size, the payload
    /// size, the payload) when the encoder consumed all of it into a
    /// payload that is nonempty and smaller than the block minus four;
    /// otherwise it is stored (`bv4-`, its size, the bytes). `bv4$` ends the
    /// frame. Every header must fit the remaining capacity.
    static func encodeFrame(_ source: UnsafeBufferPointer<UInt8>, into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        let blockLimit = 0x10000
        var encoder = LZ4SequenceEncoder()
        var frame = [UInt8]()
        var payload = [UInt8]()
        let blockCount = (source.count + blockLimit - 1) / blockLimit
        frame.reserveCapacity(min(output.count, source.count + 8 * blockCount + 4))
        var room = output.count
        var base = 0
        var start = 0
        func append32(_ value: Int) {
            for byte in 0..<4 { frame.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
        }
        while start < source.count {
            guard room >= 12 else { return 0 }
            let count = min(source.count - start, blockLimit)
            payload.removeAll(keepingCapacity: true)
            let consumed = encoder.encode(
                source, base: base, start: start, count: count, appendingTo: &payload,
                capacity: room - 12, emitsFinalLiterals: true)
            if consumed == count, !payload.isEmpty, payload.count + 12 < count + 8 {
                append32(0x3134_7662)
                append32(count)
                append32(payload.count)
                frame += payload
                room -= payload.count + 12
            } else {
                room -= 8 + count
                guard room >= 0 else { return 0 }
                append32(0x2d34_7662)
                append32(count)
                frame += source[start..<(start + count)]
            }
            start += count
            if start - base >= 0x6000_0000 {
                encoder.rebase(by: 0x4000_0000)
                base += 0x4000_0000
            }
        }
        guard room >= 4, let destination = output.baseAddress else { return 0 }
        append32(0x2434_7662)
        destination.update(from: frame, count: frame.count)
        return frame.count
    }
}

/// The platform's LZ4 sequence encoder.
///
/// A 4096-entry table maps a 12-bit hash ((word * 0x9e3779b1 mod 2^32) >>
/// 20) of four input bytes to the last position and word seen; it starts
/// with every position 0x80000000 (never a valid distance). The search
/// takes five positions per step from one 8-byte load: it records
/// positions p and p + 1, then checks p, records p + 2, checks p + 1, and so
/// on, checking p + 4 last, so a position is checked only after its
/// successor is recorded. A candidate matches when its word is equal and
/// the distance is 1 through 65535. The match then grows forward 8 bytes
/// at a time (at least once, then while it ends before the last 128 bytes
/// of the block) to the first differing byte, and backward while it stays
/// after the pending literals and its source stays after the base. The
/// next search starts at the match end. Positions in the last 128 bytes
/// are never searched; they and anything unmatched end the block as one
/// literal run.
///
/// Output must stay 128 bytes short of the capacity while sequences are
/// written; the final literal run may use all of it.
struct LZ4SequenceEncoder {
    private static let margin = 128
    private static let unset: UInt32 = 0x8000_0000
    private static let unsetEntry = UInt64(unset) << 32
    /// Hash entries: a position in the high word and the input bytes that placed it in the low word.
    private var entries = [UInt64](repeating: LZ4SequenceEncoder.unsetEntry, count: 4096)

    /// Moves every recorded position down by `amount` (positions that would
    /// fall below zero become unset).
    mutating func rebase(by amount: UInt32) {
        for index in entries.indices {
            let position = UInt32(truncatingIfNeeded: entries[index] >> 32)
            guard position != Self.unset else { continue }
            let shifted = position >> 30 == 0 ? Self.unset : position &- amount
            entries[index] = entries[index] & 0xffff_ffff | UInt64(shifted) << 32
        }
    }

    /// Moves every entry, unset ones included, down by `amount` with
    /// wrapping arithmetic: the stream encoder's per-block shift, after which
    /// positions count from the previous block's start.
    mutating func shiftPositions(down amount: UInt32) {
        for index in entries.indices {
            let position = UInt32(truncatingIfNeeded: entries[index] >> 32)
            entries[index] = entries[index] & 0xffff_ffff | UInt64(position &- amount) << 32
        }
    }

    /// Encodes `count` bytes of `source` from `start`, with positions counted
    /// from `base`, appending at most `capacity` bytes to `output`. Returns
    /// how many input bytes were encoded: fewer than `count` when the output
    /// ran out, or when `emitsFinalLiterals` is false (bytes after the last
    /// match are left).
    mutating func encode(
        _ source: UnsafeBufferPointer<UInt8>, base: Int, start: Int, count: Int,
        appendingTo output: inout [UInt8], capacity: Int, emitsFinalLiterals: Bool
    ) -> Int {
        let raw = UnsafeRawBufferPointer(source)
        func load64(_ position: Int) -> UInt64 {
            UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt64.self))
        }
        let outputStart = output.count
        let outputEnd = outputStart + capacity
        let sequenceEnd = outputEnd - Self.margin
        let blockEnd = start + count
        let searchEnd = blockEnd - Self.margin
        guard sequenceEnd >= outputStart else { return 0 }
        output.reserveCapacity(outputStart + min(capacity, count + count / 255 + 16))
        var literalStart = start

        func appendLength(_ value: Int) {
            var value = value
            while value >= 255 {
                output.append(255)
                value -= 255
            }
            output.append(UInt8(value))
        }

        if searchEnd >= literalStart {
            var position = literalStart
            var outputRanOut = false
            entries.withUnsafeMutableBufferPointer { entryBuffer in
                guard let table = entryBuffer.baseAddress else {
                    preconditionFailure("the fixed-size LZ4 hash table is never empty")
                }
                sequences: while true {
                    var match: (start: Int, distance: Int)?
                    search: repeat {
                        let quad = load64(position)
                        let offset = UInt32(truncatingIfNeeded: position - base)

                        // The five positions of one load enter the table in a fixed order, with
                        // each position checked only after its successor has been recorded.
                        // Keeping the replaced entries in scalars preserves collisions exactly;
                        // using the table storage directly avoids redundant bounds checks.
                        let word0 = UInt32(truncatingIfNeeded: quad)
                        let slot0 = Int((word0 &* 0x9e37_79b1) >> 20)
                        let entry0 = table[slot0]
                        let previousPosition0 = UInt32(truncatingIfNeeded: entry0 >> 32)
                        let previousWord0 = UInt32(truncatingIfNeeded: entry0)
                        table[slot0] = UInt64(offset) << 32 | UInt64(word0)

                        let word1 = UInt32(truncatingIfNeeded: quad >> 8)
                        let slot1 = Int((word1 &* 0x9e37_79b1) >> 20)
                        let entry1 = table[slot1]
                        let previousPosition1 = UInt32(truncatingIfNeeded: entry1 >> 32)
                        let previousWord1 = UInt32(truncatingIfNeeded: entry1)
                        table[slot1] = UInt64(offset &+ 1) << 32 | UInt64(word1)

                        if word0 == previousWord0 {
                            let distance = offset &- previousPosition0
                            if distance > 0, distance < 0x10000 {
                                match = (position, Int(distance))
                                break search
                            }
                        }

                        let word2 = UInt32(truncatingIfNeeded: quad >> 16)
                        let slot2 = Int((word2 &* 0x9e37_79b1) >> 20)
                        let entry2 = table[slot2]
                        let previousPosition2 = UInt32(truncatingIfNeeded: entry2 >> 32)
                        let previousWord2 = UInt32(truncatingIfNeeded: entry2)
                        table[slot2] = UInt64(offset &+ 2) << 32 | UInt64(word2)

                        if word1 == previousWord1 {
                            let distance = (offset &+ 1) &- previousPosition1
                            if distance > 0, distance < 0x10000 {
                                match = (position + 1, Int(distance))
                                break search
                            }
                        }

                        let word3 = UInt32(truncatingIfNeeded: quad >> 24)
                        let slot3 = Int((word3 &* 0x9e37_79b1) >> 20)
                        let entry3 = table[slot3]
                        let previousPosition3 = UInt32(truncatingIfNeeded: entry3 >> 32)
                        let previousWord3 = UInt32(truncatingIfNeeded: entry3)
                        table[slot3] = UInt64(offset &+ 3) << 32 | UInt64(word3)

                        if word2 == previousWord2 {
                            let distance = (offset &+ 2) &- previousPosition2
                            if distance > 0, distance < 0x10000 {
                                match = (position + 2, Int(distance))
                                break search
                            }
                        }

                        let word4 = UInt32(truncatingIfNeeded: quad >> 32)
                        let slot4 = Int((word4 &* 0x9e37_79b1) >> 20)
                        let entry4 = table[slot4]
                        let previousPosition4 = UInt32(truncatingIfNeeded: entry4 >> 32)
                        let previousWord4 = UInt32(truncatingIfNeeded: entry4)
                        table[slot4] = UInt64(offset &+ 4) << 32 | UInt64(word4)

                        if word3 == previousWord3 {
                            let distance = (offset &+ 3) &- previousPosition3
                            if distance > 0, distance < 0x10000 {
                                match = (position + 3, Int(distance))
                                break search
                            }
                        }

                        if word4 == previousWord4 {
                            let distance = (offset &+ 4) &- previousPosition4
                            if distance > 0, distance < 0x10000 {
                                match = (position + 4, Int(distance))
                                break search
                            }
                        }
                        position += 5
                    } while position < searchEnd
                    guard let match else { break sequences }
                    var matchStart = match.0
                    let distance = match.1

                    var matchEnd = matchStart + 4
                    var foundDifference = false
                    while matchEnd + 32 <= searchEnd {
                        let difference0 = load64(matchEnd) ^ load64(matchEnd - distance)
                        let difference1 = load64(matchEnd + 8) ^ load64(matchEnd + 8 - distance)
                        let difference2 = load64(matchEnd + 16) ^ load64(matchEnd + 16 - distance)
                        let difference3 = load64(matchEnd + 24) ^ load64(matchEnd + 24 - distance)
                        guard difference0 | difference1 | difference2 | difference3 != 0 else {
                            matchEnd += 32
                            continue
                        }
                        if difference0 != 0 {
                            matchEnd += difference0.trailingZeroBitCount / 8
                        } else if difference1 != 0 {
                            matchEnd += 8 + difference1.trailingZeroBitCount / 8
                        } else if difference2 != 0 {
                            matchEnd += 16 + difference2.trailingZeroBitCount / 8
                        } else {
                            matchEnd += 24 + difference3.trailingZeroBitCount / 8
                        }
                        foundDifference = true
                        break
                    }
                    if !foundDifference {
                        repeat {
                            let difference = load64(matchEnd) ^ load64(matchEnd - distance)
                            if difference != 0 {
                                matchEnd += difference.trailingZeroBitCount / 8
                                break
                            }
                            matchEnd += 8
                        } while matchEnd < searchEnd
                    }
                    while matchStart > literalStart, matchStart - distance > base,
                          source[matchStart - 1] == source[matchStart - distance - 1]
                    {
                        matchStart -= 1
                    }

                    let literalCount = matchStart - literalStart
                    let matchCode = matchEnd - matchStart - 4
                    var room = sequenceEnd - output.count - (literalCount + 3)
                    guard room >= 0 else {
                        outputRanOut = true
                        break sequences
                    }
                    if literalCount >= 15 {
                        room -= 1 + (literalCount - 15) / 255
                        guard room >= 0 else {
                            outputRanOut = true
                            break sequences
                        }
                    }
                    if matchCode >= 15 {
                        room -= 1 + (matchCode - 15) / 255
                        guard room >= 0 else {
                            outputRanOut = true
                            break sequences
                        }
                    }
                    output.append(UInt8(min(literalCount, 15) << 4 | min(matchCode, 15)))
                    if literalCount >= 15 { appendLength(literalCount - 15) }
                    output += source[literalStart..<matchStart]
                    output.append(UInt8(truncatingIfNeeded: distance))
                    output.append(UInt8(truncatingIfNeeded: distance >> 8))
                    if matchCode >= 15 { appendLength(matchCode - 15) }
                    literalStart = matchEnd
                    position = matchEnd
                    guard matchEnd < searchEnd, output.count < sequenceEnd else { break sequences }
                }
            }
            if outputRanOut { return literalStart - start }
        }

        guard emitsFinalLiterals else { return literalStart - start }
        let remaining = blockEnd - literalStart
        guard remaining > 0 else { return literalStart - start }
        var room = outputEnd - output.count - 1 - remaining
        guard room > 0 else { return literalStart - start }
        if remaining < 15 {
            output.append(UInt8(remaining << 4))
        } else {
            room -= 1 + (remaining - 15) / 255
            guard room >= 0 else { return literalStart - start }
            output.append(0xf0)
            appendLength(remaining - 15)
        }
        output += source[literalStart..<blockEnd]
        return count
    }
}
