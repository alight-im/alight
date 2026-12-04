/// The platform's LZFSE buffer encoder, byte for byte.
///
/// Inputs under 4096 bytes are coded as one LZVN block (`bvxn`, raw size,
/// payload size, payload) when the LZVN encoder (`LZVNEncoder`, 14-bit
/// hash for 0x801, 11-bit for 0x802) succeeds into the capacity less 16
/// with a payload smaller than the input. Larger inputs go through the
/// match search below and FSE blocks (`bvx2`). Whenever that fails, the
/// input is stored (`bvx-`, size, bytes) if it fits. `bvx$` ends the stream.
enum LZFSEEncoder {
    struct Parameters {
        let hashBits: Int
        let matchesPerBlock: Int
        let literalsPerBlock: Int
        let lzvnHashBits: Int

        /// 0x801 (and the default), 0x802 and 0x891.
        init?(algorithm: UInt32) {
            switch algorithm {
            case 0x801: (hashBits, matchesPerBlock, literalsPerBlock, lzvnHashBits) = (14, 10_000, 40_000, 14)
            case 0x802: (hashBits, matchesPerBlock, literalsPerBlock, lzvnHashBits) = (10, 2_000, 8_000, 11)
            case 0x891: (hashBits, matchesPerBlock, literalsPerBlock, lzvnHashBits) = (14, 3_750, 15_000, 14)
            default: return nil
            }
        }
    }

    static func encode(
        _ source: UnsafeBufferPointer<UInt8>, into destination: UnsafeMutableBufferPointer<UInt8>,
        parameters: Parameters
    ) -> Int {
        guard let target = destination.baseAddress else { return 0 }
        let capacity = destination.count
        func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var encoded: [UInt8]?
        if source.count < 4096 {
            if source.count >= 8, capacity >= 17 {
                var payload = [UInt8](repeating: 0, count: capacity - 16)
                let count = payload.withUnsafeMutableBufferPointer {
                    LZVNEncoder.encode(source, into: $0, hashBits: parameters.lzvnHashBits)
                }
                if count != 0, count < source.count {
                    encoded = Array("bvxn".utf8) + le32(source.count) + le32(count) + payload.prefix(count)
                        + Array("bvx$".utf8)
                }
            }
        } else if source.count < 0x7fff_ffff {
            var encoder = LZFSEMatchEncoder(source: source, capacity: capacity, parameters: parameters)
            if encoder.encode() { encoded = encoder.output }
        }
        if encoded == nil {
            guard source.count <= 0x7fff_fffe, source.count + 12 <= capacity else { return 0 }
            encoded = Array("bvx-".utf8) + le32(source.count) + Array(source) + Array("bvx$".utf8)
        }
        guard let encoded else { return 0 }
        target.update(from: encoded, count: encoded.count)
        return encoded.count
    }
}

/// The LZFSE match search and block coder.
///
/// Each hash bucket ((value * 0x9e3779b1 mod 2^32) >> (32 - bits) of the
/// 4-byte value at a position) keeps the last four positions and values,
/// newest first, starting as position -4 * 262139 with value 0. Positions 0
/// through length - 9 are visited in order and entered after being
/// examined; positions inside an emitted match are not examined.
///
/// At a position, every entry with the same 4-byte value and a distance of
/// at most 262139 is measured (8 bytes at a time from length 4 while the
/// length is below length - position - 8; only 4 when that is under 5); the
/// longest wins, the first on ties. It is capped at 235900, grown backward
/// while it stays after the pending literals and its source after the
/// start, and then: 40 bytes or more is emitted at once (dropping any
/// pending match); with nothing pending it becomes pending; a pending match
/// ending at or before it is emitted and it becomes pending; otherwise the
/// longer of the two (pending on ties) is emitted and nothing stays
/// pending. With no match and at least 946 pending literal bytes, the
/// pending match is emitted, or else 315 literals are. At the end the
/// pending match and the remaining literals are emitted, the last block is
/// coded and `bvx$` written.
///
/// Emitting splits literal runs over 315 into runs of 315 (match length 0,
/// distance 1) and matches over 2359 into pieces of 2359. A block takes at
/// most `matchesPerBlock - 8` matches and keeps `literalsPerBlock` - 16
/// literal bytes of headroom; an emission that does not fit is undone, the
/// block is coded, and the emission retried.
struct LZFSEMatchEncoder {
    private static let maxDistance = 262_139
    private static let unsetPosition = Int32(-4 * 262_139)
    /// A hash entry packs its four-byte value above the position that produced it.
    private static let unsetEntry = UInt64(UInt32(bitPattern: unsetPosition))

    let source: UnsafeBufferPointer<UInt8>
    let capacity: Int
    let parameters: LZFSEEncoder.Parameters
    private(set) var output: [UInt8] = []
    private var literalStart = 0
    private var literals: [UInt8] = []
    private var literalLengths: [Int] = []
    private var matchLengths: [Int] = []
    private var distances: [Int] = []

    init(source: UnsafeBufferPointer<UInt8>, capacity: Int, parameters: LZFSEEncoder.Parameters) {
        self.source = source
        self.capacity = capacity
        self.parameters = parameters
        output.reserveCapacity(min(capacity, source.count + source.count / 8 + 4_096))
        literals.reserveCapacity(parameters.literalsPerBlock)
        literalLengths.reserveCapacity(parameters.matchesPerBlock)
        matchLengths.reserveCapacity(parameters.matchesPerBlock)
        distances.reserveCapacity(parameters.matchesPerBlock)
    }

    @inline(__always) private func load32(_ position: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawBufferPointer(source).loadUnaligned(fromByteOffset: position, as: UInt32.self))
    }

    @inline(__always) private func load64(_ position: Int) -> UInt64 {
        UInt64(littleEndian: UnsafeRawBufferPointer(source).loadUnaligned(fromByteOffset: position, as: UInt64.self))
    }

    /// Runs the whole encode; false when the output does not fit.
    mutating func encode() -> Bool {
        let count = source.count
        let bucketCount = 1 << parameters.hashBits
        // Four entries per bucket form a newest-first ring. Insertion replaces the oldest
        // entry, which is exactly the entry a shifting four-deep history would drop.
        var entries = [UInt64](repeating: Self.unsetEntry, count: 4 * bucketCount)
        var newest = [UInt8](repeating: 0, count: bucketCount)
        var pending: (start: Int, reference: Int, length: Int)?
        for position in 0..<(count - 8) {
            let value = load32(position)
            let hash = Int((value &* 0x9e37_79b1) >> UInt32(32 - parameters.hashBits))
            let bucket = 4 * hash
            let first = Int(newest[hash])
            if position >= literalStart {
                var bestLength = 0
                var bestReference = 0
                for step in 0..<4 {
                    let entry = entries[bucket + ((first + step) & 3)]
                    guard UInt32(truncatingIfNeeded: entry >> 32) == value else { continue }
                    let reference = Int(Int32(bitPattern: UInt32(truncatingIfNeeded: entry)))
                    guard reference + Self.maxDistance >= position else { continue }
                    var length = 4
                    let limit = count - position - 8
                    if limit >= 5 {
                        while true {
                            let difference = load64(reference + length) ^ load64(position + length)
                            if difference != 0 {
                                length += difference.trailingZeroBitCount / 8
                                break
                            }
                            length += 8
                            if length >= limit { break }
                        }
                    }
                    if length > bestLength {
                        bestLength = length
                        bestReference = reference
                    }
                }
                if bestLength == 0 {
                    if position - literalStart >= 946 {
                        if let held = pending {
                            guard emit(held) else { return false }
                            pending = nil
                        } else {
                            guard emit((literalStart + 315, literalStart + 314, 0)) else { return false }
                        }
                    }
                } else {
                    var start = position
                    var reference = bestReference
                    while start > literalStart, reference > 0, source[reference - 1] == source[start - 1] {
                        start -= 1
                        reference -= 1
                    }
                    let incoming = (start: start, reference: reference,
                                    length: min(bestLength, 235_900) + position - start)
                    if incoming.length >= 40 {
                        guard emit(incoming) else { return false }
                        pending = nil
                    } else if let held = pending {
                        if held.start + held.length <= incoming.start {
                            guard emit(held) else { return false }
                            pending = incoming
                        } else {
                            guard emit(incoming.length > held.length ? incoming : held) else { return false }
                            pending = nil
                        }
                    } else {
                        pending = incoming
                    }
                }
            }
            let insertion = (first + 3) & 3
            entries[bucket + insertion] = UInt64(value) << 32 | UInt64(UInt32(truncatingIfNeeded: position))
            newest[hash] = UInt8(insertion)
        }
        if let held = pending {
            guard emit(held) else { return false }
        }
        if count > literalStart {
            guard emit((count, count - 1, 0)) else { return false }
        }
        guard codeBlock(), output.count + 4 <= capacity else { return false }
        output += Array("bvx$".utf8)
        return true
    }

    private mutating func emit(_ match: (start: Int, reference: Int, length: Int)) -> Bool {
        if push(match) { return true }
        guard codeBlock() else { return false }
        return push(match)
    }

    private mutating func push(_ match: (start: Int, reference: Int, length: Int)) -> Bool {
        let saved = (literalLengths.count, literals.count, literalStart)
        func entry(_ literalCount: Int, _ matchLength: Int, _ distance: Int) -> Bool {
            guard literalLengths.count + 9 <= parameters.matchesPerBlock,
                  literals.count + literalCount + 16 <= parameters.literalsPerBlock
            else { return false }
            literalLengths.append(literalCount)
            matchLengths.append(matchLength)
            distances.append(distance)
            literals += source[literalStart..<(literalStart + literalCount)]
            literalStart += literalCount + matchLength
            return true
        }
        var literalCount = match.start - literalStart
        var matchLength = match.length
        let distance = match.start - match.reference
        var fits = true
        while fits, literalCount > 315 {
            fits = entry(315, 0, 1)
            literalCount -= 315
        }
        while fits, matchLength > 2359 {
            fits = entry(literalCount, 2359, distance)
            literalCount = 0
            matchLength -= 2359
        }
        if fits, literalCount > 0 || matchLength > 0 { fits = entry(literalCount, matchLength, distance) }
        if !fits {
            literalLengths.removeSubrange(saved.0...)
            matchLengths.removeSubrange(saved.0...)
            distances.removeSubrange(saved.0...)
            literals.removeSubrange(saved.1...)
            literalStart = saved.2
        }
        return fits
    }

    /// Codes the collected matches and literals as one `bvx2` block; false
    /// (state unchanged) when it does not fit.
    private mutating func codeBlock() -> Bool {
        guard !literals.isEmpty || !literalLengths.isEmpty else { return true }
        guard let block = LZFSEBlockCoder.code(
            literals: literals, literalLengths: literalLengths, matchLengths: matchLengths,
            distances: distances, room: capacity - output.count)
        else { return false }
        output += block
        literals.removeAll(keepingCapacity: true)
        literalLengths.removeAll(keepingCapacity: true)
        matchLengths.removeAll(keepingCapacity: true)
        distances.removeAll(keepingCapacity: true)
        return true
    }
}
