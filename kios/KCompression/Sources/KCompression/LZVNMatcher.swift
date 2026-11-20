/// The platform's LZVN matcher and opcode writer, shared by the buffer
/// encoder (`LZVNEncoder`) and the stream encoder (`LZVNStreamEncoder`).
///
/// Each hash bucket holds the last four positions and their 4-byte values,
/// newest first; the bucket of position p is ((value(p) & 0xffffff) *
/// 0x9e3779b1 mod 2^32) >> (32 - bits). `scan` visits positions in order
/// and enters each in its bucket after examining it.
///
/// At a position not inside an emitted match, each bucket entry whose value
/// shares at least the low three bytes and whose distance is 1 through
/// 65535 is a candidate, and so is the previous match distance. A candidate
/// grows forward four bytes at a time while all four agree and the next
/// four still lie before the gathered end, then backward while it stays
/// after the pending literals and its source after position 0. Its gain is
/// its length less 2 (distance below 0x600), 3 (larger distances) or 1
/// (previous distance). A candidate replaces the best when its gain is
/// larger, or equal with an end more than one byte further; the first
/// candidate is kept when its gain is positive, or zero with an end past
/// position 1.
///
/// The best candidate becomes the pending match. A pending match that the
/// new one overlaps is replaced when the new gain is larger and is emitted
/// at once (nothing stays pending); one that ends before the new match
/// begins is emitted and the new match becomes pending. With no candidate
/// and at least 400 pending literal bytes, the pending match is emitted, or
/// else 271 literal bytes are.
///
/// Output is written straight to `output` from `outputEnd`; every write
/// must stay short of `outputLimit` (see `emit`), and a write that does not
/// fit leaves `outputEnd` and the matcher state as they were.
final class LZVNMatcher {
    struct Match {
        var start = 0
        var end = 0
        var length = 0
        var distance = 0
        var gain = 0
    }

    static let maximumBacklog = 400

    let hashBits: Int
    let bucketCount: Int
    /// Bucket entries: four per bucket, newest first.
    let positions: UnsafeMutablePointer<Int32>
    let values: UnsafeMutablePointer<UInt32>

    var output: UnsafeMutablePointer<UInt8>
    var outputEnd: Int
    var outputLimit: Int

    var literalStart = 0
    var previousDistance = 0
    var pending: Match?

    init(hashBits: Int, output: UnsafeMutablePointer<UInt8>, outputEnd: Int, outputLimit: Int) {
        self.hashBits = hashBits
        bucketCount = 1 << hashBits
        positions = .allocate(capacity: 4 << hashBits)
        values = .allocate(capacity: 4 << hashBits)
        self.output = output
        self.outputEnd = outputEnd
        self.outputLimit = outputLimit
    }

    deinit {
        positions.deallocate()
        values.deallocate()
    }

    /// Starts every bucket entry as position 0 with `first`, the input's first four bytes.
    func reset(first: UInt32) {
        positions.update(repeating: 0, count: 4 << hashBits)
        values.update(repeating: first, count: 4 << hashBits)
    }

    @inline(__always)
    private static func load(_ input: UnsafePointer<UInt8>, _ position: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(input + position).loadUnaligned(as: UInt32.self))
    }

    @inline(__always)
    private static func matchingBytes(_ difference: UInt32) -> Int {
        difference == 0 ? 4 : difference.trailingZeroBitCount &>> 3
    }

    @inline(__always)
    private static func improves(_ match: Match, on best: Match?) -> Bool {
        guard let best else { return match.gain > 0 || (match.gain == 0 && match.end > 1) }
        return match.gain > best.gain || (match.gain == best.gain && match.end > best.end &+ 1)
    }

    /// A candidate at `distance` whose first `matching` bytes agree.
    @inline(__always)
    private func candidate(
        _ input: UnsafePointer<UInt8>, sourceEnd: Int, at position: Int, distance: Int, matching: Int, cost: Int
    ) -> Match {
        var end = position &+ matching
        var agreeing = matching
        while agreeing == 4, end &+ 4 < sourceEnd {
            agreeing = Self.matchingBytes(Self.load(input, end) ^ Self.load(input, end &- distance))
            end &+= agreeing
        }
        var start = position
        if position > literalStart {
            var reference = position &- distance
            while start > literalStart, reference > 0, input[start &- 1] == input[reference &- 1] {
                start &-= 1
                reference &-= 1
            }
        }
        return Match(start: start, end: end, length: end &- start, distance: distance, gain: end &- start &- cost)
    }

    /// Visits `current..<scanEnd` of `input` (gathered up to `sourceEnd`).
    /// Returns false, with `current` at the position whose output did not
    /// fit (not yet entered in its bucket), when a write did not fit.
    func scan(_ input: UnsafePointer<UInt8>, current: inout Int, scanEnd: Int, sourceEnd: Int) -> Bool {
        let shift = UInt32(32 - hashBits)
        while current < scanEnd {
            let position = current
            let value = Self.load(input, position)
            let bucket = Int(((value & 0xff_ffff) &* 0x9e37_79b1) &>> shift) &<< 2
            if position >= literalStart {
                var best: Match?
                for slot in 0..<4 {
                    let matching = Self.matchingBytes(values[bucket &+ slot] ^ value)
                    let distance = position &- Int(positions[bucket &+ slot])
                    guard matching >= 3, distance >= 1, distance <= 0xffff else { continue }
                    let match = candidate(
                        input, sourceEnd: sourceEnd, at: position, distance: distance, matching: matching,
                        cost: distance < 0x600 ? 2 : 3)
                    if Self.improves(match, on: best) { best = match }
                }
                let previous = previousDistance
                if previous >= 1, previous <= 0xffff {
                    let matching = Self.matchingBytes(Self.load(input, position &- previous) ^ value)
                    if matching >= 3 {
                        let match = candidate(
                            input, sourceEnd: sourceEnd, at: position, distance: previous, matching: matching, cost: 1)
                        if Self.improves(match, on: best) { best = match }
                    }
                }
                if let incoming = best, incoming.length != 0 {
                    if let held = pending {
                        if held.end > incoming.start {
                            // The better of the two becomes pending before it is emitted.
                            let chosen = incoming.gain > held.gain ? incoming : held
                            pending = chosen
                            guard emit(chosen, input) else { return false }
                            pending = nil
                        } else {
                            guard emit(held, input) else { return false }
                            pending = incoming
                        }
                    } else {
                        pending = incoming
                    }
                } else if position &- literalStart >= Self.maximumBacklog {
                    if let held = pending {
                        guard emit(held, input) else { return false }
                        pending = nil
                    } else {
                        guard outputEnd &+ 281 < outputLimit else { return false }
                        output[outputEnd] = 0xe0
                        output[outputEnd &+ 1] = 0xff
                        (output + (outputEnd &+ 2)).update(from: input + literalStart, count: 271)
                        outputEnd &+= 273
                        literalStart &+= 271
                    }
                }
            }
            positions[bucket &+ 3] = positions[bucket &+ 2]
            positions[bucket &+ 2] = positions[bucket &+ 1]
            positions[bucket &+ 1] = positions[bucket]
            values[bucket &+ 3] = values[bucket &+ 2]
            values[bucket &+ 2] = values[bucket &+ 1]
            values[bucket &+ 1] = values[bucket]
            positions[bucket] = Int32(truncatingIfNeeded: position)
            values[bucket] = value
            current &+= 1
        }
        return true
    }

    /// Writes the literals before `match` and the match (`_emitMatch`).
    /// Literal runs take 0xE0 + (n - 16) chunks of up to 271 bytes while 16
    /// or more remain, then 0xE0 | n for 4 or more; up to three go in the
    /// match opcode. Each write must stay short of `outputLimit` (literal
    /// runs by 10 bytes, the opcode by 8); otherwise nothing is committed.
    func emit(_ match: Match, _ input: UnsafePointer<UInt8>) -> Bool {
        let limit = outputLimit
        let output = self.output
        var at = outputEnd
        var literal = literalStart
        var literalCount = match.start &- literalStart
        while literalCount >= 16 {
            let chunk = min(literalCount, 271)
            guard at &+ chunk &+ 10 < limit else { return false }
            output[at] = 0xe0
            output[at &+ 1] = UInt8(truncatingIfNeeded: chunk &- 16)
            (output + (at &+ 2)).update(from: input + literal, count: chunk)
            at &+= chunk &+ 2
            literal &+= chunk
            literalCount &-= chunk
        }
        if literalCount >= 4 {
            guard at &+ literalCount &+ 10 < limit else { return false }
            output[at] = 0xe0 | UInt8(truncatingIfNeeded: literalCount)
            (output + (at &+ 1)).update(from: input + literal, count: literalCount)
            at &+= literalCount &+ 1
            literal &+= literalCount
            literalCount = 0
        }
        let length = match.length
        let distance = match.distance
        let firstLength = min(length, 10 &- 2 &* literalCount)
        guard at &+ 8 < limit else { return false }
        var rest = length &- firstLength
        if distance == previousDistance {
            output[at] = literalCount == 0
                ? 0xf0 | UInt8(truncatingIfNeeded: firstLength)
                : UInt8(truncatingIfNeeded: literalCount << 6 | (firstLength &- 3) << 3 | 6)
            at &+= 1
        } else if distance <= 0x5ff {
            output[at] = UInt8(truncatingIfNeeded: literalCount << 6 | (firstLength &- 3) << 3 | distance >> 8)
            output[at &+ 1] = UInt8(truncatingIfNeeded: distance)
            at &+= 2
        } else if length <= 0x22, distance < 0x4000, rest != 0 {
            let code = length &- 3
            output[at] = UInt8(truncatingIfNeeded: 0xa0 &+ (literalCount << 3) &+ (code >> 2))
            let packed = (code & 3) | distance << 2
            output[at &+ 1] = UInt8(truncatingIfNeeded: packed)
            output[at &+ 2] = UInt8(truncatingIfNeeded: packed >> 8)
            at &+= 3
            rest = 0
        } else {
            output[at] = UInt8(truncatingIfNeeded: literalCount << 6 | (firstLength &- 3) << 3 | 7)
            output[at &+ 1] = UInt8(truncatingIfNeeded: distance)
            output[at &+ 2] = UInt8(truncatingIfNeeded: distance >> 8)
            at &+= 3
        }
        for index in 0..<literalCount { output[at &+ index] = input[literal &+ index] }
        at &+= literalCount
        while rest >= 16 {
            guard at &+ 2 < limit else { return false }
            let chunk = min(rest, 271)
            output[at] = 0xf0
            output[at &+ 1] = UInt8(truncatingIfNeeded: chunk &- 16)
            at &+= 2
            rest &-= chunk
        }
        if rest > 0 {
            guard at &+ 1 < limit else { return false }
            output[at] = 0xf0 | UInt8(truncatingIfNeeded: rest)
            at &+= 1
        }
        guard at < limit else { return false }
        outputEnd = at
        previousDistance = distance
        literalStart = match.end
        return true
    }

    /// Writes every literal from `literalStart` to `sourceEnd` in runs of up
    /// to 271, all or nothing: each run must stay 10 bytes short of the limit.
    func appendFinalLiterals(_ input: UnsafePointer<UInt8>, sourceEnd: Int) -> Bool {
        var at = outputEnd
        var literal = literalStart
        while literal < sourceEnd {
            let chunk = min(sourceEnd &- literal, 271)
            guard at &+ chunk &+ 10 < outputLimit else { return false }
            if chunk >= 16 {
                output[at] = 0xe0
                output[at &+ 1] = UInt8(truncatingIfNeeded: chunk &- 16)
                at &+= 2
            } else {
                output[at] = 0xe0 | UInt8(truncatingIfNeeded: chunk)
                at &+= 1
            }
            (output + at).update(from: input + literal, count: chunk)
            at &+= chunk
            literal &+= chunk
        }
        outputEnd = at
        literalStart = sourceEnd
        return true
    }

    /// Writes the 8-byte end-of-stream opcode; the caller checks the room.
    func appendEndMarker() {
        (output + outputEnd).update(repeating: 0, count: 8)
        output[outputEnd] = 6
        outputEnd &+= 8
    }
}
