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
        var room = output.count
        var base = 0
        var start = 0
        func append32(_ value: Int) {
            for byte in 0..<4 { frame.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) }
        }
        while start < source.count {
            guard room >= 12 else { return 0 }
            let count = min(source.count - start, blockLimit)
            var payload = [UInt8]()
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
    private var positions = [UInt32](repeating: LZ4SequenceEncoder.unset, count: 4096)
    private var words = [UInt32](repeating: 0, count: 4096)

    /// Moves every recorded position down by `amount` (positions that would
    /// fall below zero become unset).
    mutating func rebase(by amount: UInt32) {
        for index in positions.indices where positions[index] != Self.unset {
            positions[index] = positions[index] >> 30 == 0 ? Self.unset : positions[index] &- amount
        }
    }

    /// Moves every entry, unset ones included, down by `amount` with
    /// wrapping arithmetic: the stream encoder's per-block shift, after which
    /// positions count from the previous block's start.
    mutating func shiftPositions(down amount: UInt32) {
        for index in positions.indices { positions[index] &-= amount }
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
            var previousPositions = SIMD8<UInt32>()
            var previousWords = SIMD8<UInt32>()
            sequences: while true {
                var match: (start: Int, distance: Int)?
                search: repeat {
                    let quad = load64(position)
                    let offset = UInt32(truncatingIfNeeded: position - base)
                    func record(_ step: Int) {
                        let word = UInt32(truncatingIfNeeded: quad >> UInt64(8 * step))
                        let slot = Int((word &* 0x9e37_79b1) >> 20)
                        previousPositions[step] = positions[slot]
                        previousWords[step] = words[slot]
                        positions[slot] = offset &+ UInt32(step)
                        words[slot] = word
                    }
                    func check(_ step: Int) -> Int? {
                        let word = UInt32(truncatingIfNeeded: quad >> UInt64(8 * step))
                        let distance = (offset &+ UInt32(step)) &- previousPositions[step]
                        guard word == previousWords[step], distance > 0, distance < 0x10000 else { return nil }
                        return Int(distance)
                    }
                    record(0)
                    for step in 0..<5 {
                        if step < 4 { record(step + 1) }
                        if let distance = check(step) {
                            match = (position + step, distance)
                            break search
                        }
                    }
                    position += 5
                } while position < searchEnd
                guard let match else { break sequences }
                var matchStart = match.0
                let distance = match.1

                var matchEnd = matchStart + 4
                repeat {
                    let difference = load64(matchEnd) ^ load64(matchEnd - distance)
                    if difference != 0 {
                        matchEnd += difference.trailingZeroBitCount / 8
                        break
                    }
                    matchEnd += 8
                } while matchEnd < searchEnd
                while matchStart > literalStart, matchStart - distance > base,
                      source[matchStart - 1] == source[matchStart - distance - 1]
                {
                    matchStart -= 1
                }

                let literalCount = matchStart - literalStart
                let matchCode = matchEnd - matchStart - 4
                var room = sequenceEnd - output.count - (literalCount + 3)
                guard room >= 0 else { return literalStart - start }
                if literalCount >= 15 {
                    room -= 1 + (literalCount - 15) / 255
                    guard room >= 0 else { return literalStart - start }
                }
                if matchCode >= 15 {
                    room -= 1 + (matchCode - 15) / 255
                    guard room >= 0 else { return literalStart - start }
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
