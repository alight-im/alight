// Exact port of libcompression's iBoot LZFSE buffer decoder (`_lzfse_decode_buffer_iboot`,
// algorithm value 0x8A1) as shipped on macOS 27 arm64e.

/// Decodes an LZFSE stream exactly as `compression_decode_buffer(dst, capacity, src, count, NULL, 0x8A1)`.
///
/// ## Format
/// The stream is a sequence of blocks, each starting with a 4-byte little-endian magic:
/// - `bvx-` raw: `u32 length`, then `length` bytes copied to the output.
/// - `bvxn` LZVN: `u32 rawByteCount` (ignored), `u32 payloadByteCount`, then an LZVN opcode stream.
/// - `bvx2` LZFSE with a packed v2 header (`header_size` in the low 32 bits of its third packed word,
///   followed by bit-packed symbol frequencies); `bvx1` LZFSE with a raw 0x304-byte v1 header.
/// - `bvx$` end of stream.
///
/// ## Rules (all failures return 0)
/// - The destination pointer and `destination + capacity` must both be 4-byte aligned (the iBoot
///   decoder writes the output a 32-bit word at a time); the source must hold at least 4 bytes.
/// - Only reaching `bvx$` returns a non-zero value: the number of bytes written. A stream that ends
///   without `bvx$`, an unknown magic, a block that runs past the source end or fewer than 4 bytes
///   left for the next magic returns 0.
/// - `bvx-` and LZFSE blocks fail when the output is full. LZVN blocks never fail on a full output:
///   literals and matches beyond `capacity` are silently dropped, and so are matches with distance 0.
/// - LZFSE blocks: the decoded v1 header must satisfy `d_state <= 255`, `n_literals <= 40000`,
///   `n_matches <= 10000`, literal states `<= 1023`, L/M states `<= 63`, frequency sums
///   `L, M <= 64`, `D <= 256`, literals `<= 1024`, and header plus payload within the source. Bit
///   streams are read backwards and may reach back to the start of the whole source (not just the
///   block). Literals are decoded 4 at a time, only as matches consume them; a block without
///   matches emits nothing. A match distance of 0 repeats the previous distance (0 at block start).
/// - The FSE decoding tables live in a scratch area zeroed once per call, so a block whose
///   frequencies sum below the state count reuses entries left by earlier blocks of the same call.
/// - The block's `n_raw_bytes` fields are ignored.
///
/// A match whose distance reaches before the start of the output makes Apple read memory before
/// `destination`; those bytes are undetermined. This port substitutes zero bytes there (the return
/// value is still exact) and `decodeReportingUndefinedReads` reports that it happened.
enum LZFSEIBootBufferDecoder {
    /// Decodes `count` bytes at `source` into `destination` (at most `capacity` bytes).
    /// - Returns: the number of bytes written, or 0 on any error.
    static func decode(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> Int {
        decodeReportingUndefinedReads(source, count: count, into: destination, capacity: capacity).size
    }

    /// `decode`, also reporting whether a match reached before `destination`, where the platform
    /// reads memory the input does not determine.
    static func decodeReportingUndefinedReads(
        _ source: UnsafePointer<UInt8>,
        count: Int,
        into destination: UnsafeMutablePointer<UInt8>,
        capacity: Int
    ) -> (size: Int, readBeforeDestination: Bool) {
        guard count >= 0, capacity >= 0 else { return (0, false) }
        let address = UInt(bitPattern: destination)
        guard address & 3 == 0, (address &+ UInt(capacity)) & 3 == 0, count >= 4 else { return (0, false) }
        var decoder = StreamDecoder(
            source: UnsafeBufferPointer(start: source, count: count),
            output: LZFSEIBootOutputBuffer(start: destination, capacity: capacity)
        )
        do {
            let size = try decoder.run()
            return (size, decoder.output.readBeforeStart)
        } catch {
            return (0, decoder.output.readBeforeStart)
        }
    }
}

// MARK: - Failure

private struct DecodeFailure: Error {}

// MARK: - Source access

extension UnsafeBufferPointer<UInt8> {
    /// Little-endian loads; callers guarantee `offset + size <= count`.
    fileprivate func loadUInt16(at offset: Int) -> UInt16 {
        UInt16(littleEndian: UnsafeRawPointer(baseAddress! + offset).loadUnaligned(as: UInt16.self))
    }

    fileprivate func loadUInt32(at offset: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(baseAddress! + offset).loadUnaligned(as: UInt32.self))
    }

    fileprivate func loadUInt64(at offset: Int) -> UInt64 {
        UInt64(littleEndian: UnsafeRawPointer(baseAddress! + offset).loadUnaligned(as: UInt64.self))
    }

    /// Loads the low `byteCount` (0...8) bytes at `offset` as a little-endian integer.
    fileprivate func loadLowBytes(at offset: Int, byteCount: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<byteCount {
            value |= UInt64(self[offset + index]) << (8 * index)
        }
        return value
    }
}

/// `(1 << n) - 1`, with all ones for `n >= 64`.
private func lowMask(_ n: Int) -> UInt64 {
    n >= 64 ? .max : (1 << UInt64(n)) &- 1
}

// MARK: - Output

/// The destination, written byte by byte; a write fails once `capacity` bytes are written.
private struct LZFSEIBootOutputBuffer {
    let start: UnsafeMutablePointer<UInt8>
    let capacity: Int
    private(set) var position = 0
    /// Whether a match read before `start`, where the platform reads undetermined memory.
    private(set) var readBeforeStart = false

    init(start: UnsafeMutablePointer<UInt8>, capacity: Int) {
        self.start = start
        self.capacity = capacity
    }

    mutating func append(_ byte: UInt8) throws(DecodeFailure) {
        guard position < capacity else { throw DecodeFailure() }
        start[position] = byte
        position += 1
    }

    mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) throws(DecodeFailure) {
        for byte in bytes {
            try append(byte)
        }
    }

    /// Writes the leading bytes of `bytes` that fit. The LZVN block decoder carries on past a full
    /// destination, so running out of room is not a failure there.
    mutating func appendPrefix(_ bytes: UnsafeBufferPointer<UInt8>) {
        for byte in bytes {
            guard position < capacity else { return }
            start[position] = byte
            position += 1
        }
    }

    /// Copies up to `length` bytes from `distance` bytes back, stopping at a full destination and
    /// writing nothing for distance 0. The LZVN block decoder carries on past both.
    mutating func appendMatchPrefix(length: UInt32, distance: UInt32) {
        guard distance != 0 else { return }
        for _ in 0..<length {
            guard position < capacity else { return }
            let from = position - Int(distance)
            if from < 0 { readBeforeStart = true }
            start[position] = from >= 0 ? start[from] : 0
            position += 1
        }
    }

    /// Copies `length` bytes from `distance` bytes back. Distance 0 fails unless `length` is 0.
    /// Bytes before the start of the output are undetermined in Apple's decoder; zero is used.
    mutating func appendMatch(length: UInt32, distance: UInt32) throws(DecodeFailure) {
        guard distance != 0 else {
            if length != 0 { throw DecodeFailure() }
            return
        }
        for _ in 0..<length {
            let from = position - Int(distance)
            if from < 0 { readBeforeStart = true }
            try append(from >= 0 ? start[from] : 0)
        }
    }
}

// MARK: - FSE tables

private struct ValueDecoderEntry {
    var totalBits: UInt8 = 0
    var valueBits: UInt8 = 0
    var delta: UInt16 = 0
    var base: UInt32 = 0
}

private struct LiteralDecoderEntry {
    var bits: UInt8 = 0
    var symbol: UInt8 = 0
    var delta: UInt16 = 0
}

private enum LZFSEConstants {
    static let literalStateCount = 1024
    static let lStateCount = 64
    static let mStateCount = 64
    static let dStateCount = 256

    static let lExtraBits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 8]
    static let lBase: [UInt32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 20, 28, 60]
    static let mExtraBits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 8, 11]
    static let mBase: [UInt32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 24, 56, 312]
    static let dExtraBits: [UInt8] = (0..<64).map { UInt8($0 / 4) }
    static let dBase: [UInt32] = [
        0, 1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 28, 36, 44, 52, 60, 76, 92, 108, 124, 156, 188, 220,
        252, 316, 380, 444, 508, 636, 764, 892, 1020, 1276, 1532, 1788, 2044, 2556, 3068, 3580, 4092,
        5116, 6140, 7164, 8188, 10236, 12284, 14332, 16380, 20476, 24572, 28668, 32764, 40956, 49148,
        57340, 65532, 81916, 98300, 114684, 131068, 163836, 196604, 229372,
    ]
    /// Bit lengths and values of the variable-length frequency codes of a `bvx2` header.
    static let frequencyCodeBits: [Int] = [
        2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14, 2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14,
    ]
    static let frequencyCodeValues: [UInt16] = [
        0, 2, 1, 4, 0, 3, 1, 0, 0, 2, 1, 5, 0, 3, 1, 0, 0, 2, 1, 6, 0, 3, 1, 0, 0, 2, 1, 7, 0, 3, 1, 0,
    ]
}

/// The table-building spread shared by literal and value tables: for each symbol with frequency
/// `f`, `f` consecutive states, each with a bit count `k` and a state delta.
private func forEachState(
    frequencies: ArraySlice<UInt16>,
    stateCountLog: Int,
    _ body: (_ symbol: Int, _ bits: Int, _ delta: UInt16) -> Void
) {
    let stateCount = 1 << stateCountLog
    let leadingZerosOfStateCount = 31 - stateCountLog
    for (symbol, frequency) in frequencies.enumerated() where frequency != 0 {
        let f = Int(frequency)
        let k = UInt32(f).leadingZeroBitCount - leadingZerosOfStateCount
        let j0 = ((2 * stateCount) >> k) - f
        for j in 0..<f {
            if j >= j0 {
                body(symbol, k - 1, UInt16(truncatingIfNeeded: (j - j0) << (k - 1)))
            } else {
                body(symbol, k, UInt16(truncatingIfNeeded: ((f + j) << k) - stateCount))
            }
        }
    }
}

private struct DecoderTables {
    var literal = [LiteralDecoderEntry](repeating: .init(), count: LZFSEConstants.literalStateCount)
    var l = [ValueDecoderEntry](repeating: .init(), count: LZFSEConstants.lStateCount)
    var m = [ValueDecoderEntry](repeating: .init(), count: LZFSEConstants.mStateCount)
    var d = [ValueDecoderEntry](repeating: .init(), count: LZFSEConstants.dStateCount)

    /// Rebuilds the entries the frequencies cover; entries past the frequency sum keep their values.
    mutating func update(from header: BlockHeader) {
        var index = 0
        forEachState(frequencies: header.literalFrequencies, stateCountLog: 10) { symbol, bits, delta in
            literal[index] = LiteralDecoderEntry(bits: UInt8(bits), symbol: UInt8(symbol), delta: delta)
            index += 1
        }
        Self.build(&l, header.lFrequencies, stateCountLog: 6, LZFSEConstants.lExtraBits, LZFSEConstants.lBase)
        Self.build(&m, header.mFrequencies, stateCountLog: 6, LZFSEConstants.mExtraBits, LZFSEConstants.mBase)
        Self.build(&d, header.dFrequencies, stateCountLog: 8, LZFSEConstants.dExtraBits, LZFSEConstants.dBase)
    }

    private static func build(
        _ table: inout [ValueDecoderEntry],
        _ frequencies: ArraySlice<UInt16>,
        stateCountLog: Int,
        _ extraBits: [UInt8],
        _ base: [UInt32]
    ) {
        var index = 0
        forEachState(frequencies: frequencies, stateCountLog: stateCountLog) { symbol, bits, delta in
            let valueBits = extraBits[symbol]
            table[index] = ValueDecoderEntry(
                totalBits: valueBits &+ UInt8(bits), valueBits: valueBits, delta: delta, base: base[symbol])
            index += 1
        }
    }
}

// MARK: - Block header

/// The fields of an LZFSE v1 block header (the `bvx1` layout, also what `bvx2` headers unpack to).
private struct BlockHeader {
    var magic: UInt32 = 0
    var payloadByteCount: UInt32 = 0
    var literalCount: UInt32 = 0
    var matchCount: UInt32 = 0
    var literalPayloadByteCount: UInt32 = 0
    var lmdPayloadByteCount: UInt32 = 0
    var literalBits: Int32 = 0
    var literalStates: [UInt16] = [0, 0, 0, 0]
    var lmdBits: Int32 = 0
    var lState: UInt16 = 0
    var mState: UInt16 = 0
    var dState: UInt16 = 0
    /// L (20), M (20), D (64) and literal (256) frequencies, in that order.
    var frequencies = [UInt16](repeating: 0, count: 360)

    var lFrequencies: ArraySlice<UInt16> { frequencies[0..<20] }
    var mFrequencies: ArraySlice<UInt16> { frequencies[20..<40] }
    var dFrequencies: ArraySlice<UInt16> { frequencies[40..<104] }
    var literalFrequencies: ArraySlice<UInt16> { frequencies[104..<360] }

    static let v1Size = 0x304

    /// Reads a raw `bvx1` header; the caller guarantees `v1Size` bytes at `offset`.
    init(v1 source: UnsafeBufferPointer<UInt8>, at offset: Int) {
        magic = source.loadUInt32(at: offset)
        payloadByteCount = source.loadUInt32(at: offset + 8)
        literalCount = source.loadUInt32(at: offset + 0xC)
        matchCount = source.loadUInt32(at: offset + 0x10)
        literalPayloadByteCount = source.loadUInt32(at: offset + 0x14)
        lmdPayloadByteCount = source.loadUInt32(at: offset + 0x18)
        literalBits = Int32(bitPattern: source.loadUInt32(at: offset + 0x1C))
        literalStates = (0..<4).map { source.loadUInt16(at: offset + 0x20 + 2 * $0) }
        lmdBits = Int32(bitPattern: source.loadUInt32(at: offset + 0x28))
        lState = source.loadUInt16(at: offset + 0x2C)
        mState = source.loadUInt16(at: offset + 0x2E)
        dState = source.loadUInt16(at: offset + 0x30)
        frequencies = (0..<360).map { source.loadUInt16(at: offset + 0x32 + 2 * $0) }
    }

    /// Unpacks a `bvx2` header whose `headerSize` bytes at `offset` are within the source.
    init(v2 source: UnsafeBufferPointer<UInt8>, at offset: Int, headerSize: Int) throws(DecodeFailure) {
        let v0 = source.loadUInt64(at: offset + 8)
        let v1 = source.loadUInt64(at: offset + 16)
        let v2 = source.loadUInt64(at: offset + 24)
        func field(_ word: UInt64, _ shift: UInt64, _ width: UInt64) -> UInt32 {
            UInt32(truncatingIfNeeded: (word >> shift) & ((1 << width) - 1))
        }
        magic = 0x3178_7662  // "bvx1"
        literalCount = field(v0, 0, 20)
        literalPayloadByteCount = field(v0, 20, 20)
        matchCount = field(v0, 40, 20)
        literalBits = Int32(field(v0, 60, 3)) - 7
        literalStates = [0, 10, 20, 30].map { UInt16(field(v1, $0, 10)) }
        lmdPayloadByteCount = field(v1, 40, 20)
        lmdBits = Int32(field(v1, 60, 3)) - 7
        lState = UInt16(field(v2, 32, 10))
        mState = UInt16(field(v2, 42, 10))
        dState = UInt16(field(v2, 52, 10))
        payloadByteCount = lmdPayloadByteCount &+ literalPayloadByteCount
        guard headerSize != 0x20 else { return }
        guard headerSize > 0x20 else { throw DecodeFailure() }

        // Frequencies: variable-length codes, LSB first.
        let end = offset + headerSize
        var cursor = offset + 0x20
        var accumulator: UInt32 = 0
        var bitCount = 0
        for index in 0..<360 {
            while cursor < end, bitCount <= 24 {
                accumulator |= UInt32(source[cursor]) << UInt32(bitCount)
                cursor += 1
                bitCount += 8
            }
            let code = Int(accumulator & 31)
            let length = LZFSEConstants.frequencyCodeBits[code]
            let value: UInt16 = switch length {
            case 14: UInt16((accumulator >> 4) & 0x3FF) + 24
            case 8: UInt16((accumulator >> 4) & 0xF) + 8
            default: LZFSEConstants.frequencyCodeValues[code]
            }
            frequencies[index] = value
            bitCount -= length
            guard bitCount >= 0 else { throw DecodeFailure() }
            accumulator >>= UInt32(length)
        }
        guard bitCount <= 7, cursor == end else { throw DecodeFailure() }
    }

    /// The checks the iBoot decoder applies to every LZFSE header before building tables.
    var isValid: Bool {
        func sum(_ values: ArraySlice<UInt16>) -> Int { values.reduce(0) { $0 + Int($1) } }
        return dState <= 0xFF && magic == 0x3178_7662 && literalCount <= 40000 && matchCount <= 10000
            && literalStates.allSatisfy { $0 <= 0x3FF } && lState | mState <= 0x3F
            && sum(lFrequencies) <= 64 && sum(mFrequencies) <= 64 && sum(dFrequencies) <= 256
            && sum(literalFrequencies) <= 1024
    }
}

// MARK: - Backward bit stream

/// An FSE bit stream read backwards from its end, refilled whole bytes at a time.
private struct BackwardBitReader {
    var accumulator: UInt64
    var bitCount: Int
    /// Offset in the source of the next byte group to load; never below the source start.
    var position: Int

    /// `end` is the offset just past the stream; `initialBits` is the header's bit count (-7...0).
    init(source: UnsafeBufferPointer<UInt8>, end: Int, initialBits: Int32) throws(DecodeFailure) {
        if initialBits != 0 {
            guard end >= 8 else { throw DecodeFailure() }
            position = end - 8
            accumulator = source.loadUInt64(at: position)
            guard initialBits >= -8, initialBits <= -1 else { throw DecodeFailure() }
            bitCount = Int(initialBits) + 64
        } else {
            guard end >= 7 else { throw DecodeFailure() }
            position = end - 7
            accumulator = source.loadLowBytes(at: position, byteCount: 7)
            bitCount = 56
        }
        guard accumulator >> UInt64(bitCount) == 0 else { throw DecodeFailure() }
    }

    /// Tops the accumulator up to at least 56 bits; fails when that would read before the source.
    mutating func refill(from source: UnsafeBufferPointer<UInt8>) throws(DecodeFailure) {
        let room = 63 - bitCount
        let byteCount = room >> 3
        guard position >= byteCount else { throw DecodeFailure() }
        position -= byteCount
        let bits = room & ~7
        accumulator = (accumulator << UInt64(bits)) | source.loadLowBytes(at: position, byteCount: byteCount)
        bitCount += bits
    }

    /// Removes the top `count` bits of the stream and returns them.
    mutating func take(_ count: Int) -> UInt32 {
        bitCount -= count
        let value = UInt32(truncatingIfNeeded: accumulator >> UInt64(bitCount))
        accumulator &= lowMask(bitCount)
        return value
    }

    /// Decodes one value and advances `state` through a value table.
    mutating func decodeValue(state: inout UInt16, table: [ValueDecoderEntry]) -> UInt32 {
        let entry = table[Int(state)]
        let bits = take(Int(entry.totalBits))
        state = UInt16(truncatingIfNeeded: UInt32(entry.delta) &+ (bits >> UInt32(entry.valueBits)))
        return entry.base &+ (bits & UInt32(lowMask(Int(entry.valueBits))))
    }
}

// MARK: - Stream

private struct StreamDecoder {
    let source: UnsafeBufferPointer<UInt8>
    var output: LZFSEIBootOutputBuffer
    var tables = DecoderTables()

    private enum Magic {
        static let raw: UInt32 = 0x2D78_7662  // "bvx-"
        static let lzvn: UInt32 = 0x6E78_7662  // "bvxn"
        static let lzfseV1: UInt32 = 0x3178_7662  // "bvx1"
        static let lzfseV2: UInt32 = 0x3278_7662  // "bvx2"
        static let end: UInt32 = 0x2478_7662  // "bvx$"
    }

    init(source: UnsafeBufferPointer<UInt8>, output: LZFSEIBootOutputBuffer) {
        self.source = source
        self.output = output
    }

    mutating func run() throws(DecodeFailure) -> Int {
        var offset = 0
        while true {
            switch source.loadUInt32(at: offset) {
            case Magic.lzvn: offset = try decodeLZVNBlock(at: offset)
            case Magic.lzfseV1, Magic.lzfseV2: offset = try decodeLZFSEBlock(at: offset)
            case Magic.raw: offset = try decodeRawBlock(at: offset)
            case Magic.end: return output.position
            default: throw DecodeFailure()
            }
            guard offset < source.count, offset + 4 <= source.count else { throw DecodeFailure() }
        }
    }

    private mutating func decodeRawBlock(at offset: Int) throws(DecodeFailure) -> Int {
        guard offset + 8 <= source.count else { throw DecodeFailure() }
        let length = Int(source.loadUInt32(at: offset + 4))
        guard offset + 8 + length <= source.count else { throw DecodeFailure() }
        try output.append(UnsafeBufferPointer(rebasing: source[(offset + 8)..<(offset + 8 + length)]))
        return offset + 8 + length
    }

    /// LZVN opcodes; output errors (full destination, distance 0) are ignored, as in Apple's code.
    private mutating func decodeLZVNBlock(at offset: Int) throws(DecodeFailure) -> Int {
        guard offset + 12 <= source.count else { throw DecodeFailure() }
        let payload = Int(source.loadUInt32(at: offset + 8))
        guard offset + 12 + payload <= source.count else { throw DecodeFailure() }
        var cursor = offset + 12
        var remaining = payload
        var distance: UInt32 = 0
        while remaining != 0 {
            let opcode = source[cursor]
            let op = Int(opcode)
            var literalLength = 0
            var matchLength = 0
            var opcodeLength = 1
            switch opcode {
            case 0x06:  // end of stream
                guard remaining >= 8 else { throw DecodeFailure() }
                return offset + 12 + payload
            case 0x0E, 0x16:  // nop
                break
            case 0x1E, 0x26, 0x2E, 0x36, 0x3E, 0x70...0x7F, 0xD0...0xDF:  // undefined
                throw DecodeFailure()
            case 0xA0...0xBF:  // medium distance
                literalLength = (op >> 3) & 3
                guard literalLength + 3 <= remaining else { throw DecodeFailure() }
                let word = Int(source.loadUInt16(at: cursor + 1))
                matchLength = ((word & 3) | ((op & 7) << 2)) + 3
                distance = UInt32(word >> 2)
                opcodeLength = 3
            case 0xE0:  // large literal
                guard remaining != 1 else { throw DecodeFailure() }
                let extra = Int(source[cursor + 1])
                guard extra + 18 <= remaining else { throw DecodeFailure() }
                literalLength = extra + 16
                opcodeLength = 2
            case 0xE1...0xEF:  // small literal
                literalLength = op & 15
                guard remaining > literalLength else { throw DecodeFailure() }
            case 0xF0:  // large match, previous distance
                guard remaining != 1 else { throw DecodeFailure() }
                matchLength = Int(source[cursor + 1]) + 16
                opcodeLength = 2
            case 0xF1...0xFF:  // small match, previous distance
                matchLength = op & 15
            default:
                literalLength = op >> 6
                matchLength = ((op >> 3) & 7) + 3
                switch op & 7 {
                case 7:  // large distance
                    guard literalLength + 3 <= remaining else { throw DecodeFailure() }
                    distance = UInt32(source.loadUInt16(at: cursor + 1))
                    opcodeLength = 3
                case 6:  // previous distance
                    guard remaining > literalLength else { throw DecodeFailure() }
                default:  // small distance
                    guard literalLength + 2 <= remaining else { throw DecodeFailure() }
                    distance = UInt32(source[cursor + 1]) | UInt32(op & 7) << 8
                    opcodeLength = 2
                }
            }
            let literalStart = cursor + opcodeLength
            output.appendPrefix(UnsafeBufferPointer(rebasing: source[literalStart..<(literalStart + literalLength)]))
            output.appendMatchPrefix(length: UInt32(matchLength), distance: distance)
            cursor = literalStart + literalLength
            remaining -= opcodeLength + literalLength
        }
        throw DecodeFailure()
    }

    private mutating func decodeLZFSEBlock(at offset: Int) throws(DecodeFailure) -> Int {
        let header: BlockHeader
        let headerSize: Int
        if source.loadUInt32(at: offset) == Magic.lzfseV2 {
            guard offset + 0x20 <= source.count else { throw DecodeFailure() }
            headerSize = Int(source.loadUInt32(at: offset + 0x18))
            guard headerSize >= 0x20, offset + headerSize <= source.count else { throw DecodeFailure() }
            header = try BlockHeader(v2: source, at: offset, headerSize: headerSize)
        } else {
            guard offset + BlockHeader.v1Size <= source.count else { throw DecodeFailure() }
            header = BlockHeader(v1: source, at: offset)
            headerSize = BlockHeader.v1Size
        }
        let payloadStart = offset + headerSize
        guard header.isValid, payloadStart + Int(header.payloadByteCount) <= source.count else {
            throw DecodeFailure()
        }
        tables.update(from: header)

        let literalEnd = payloadStart + Int(header.literalPayloadByteCount)
        guard literalEnd <= source.count else { throw DecodeFailure() }
        var literalStates = header.literalStates
        var literalBits = try BackwardBitReader(source: source, end: literalEnd, initialBits: header.literalBits)
        let lmdEnd = literalEnd + Int(header.lmdPayloadByteCount)
        guard lmdEnd <= source.count else { throw DecodeFailure() }
        var lmdBits = try BackwardBitReader(source: source, end: lmdEnd, initialBits: header.lmdBits)
        var lState = header.lState, mState = header.mState, dState = header.dState
        guard lState <= 0x3F, mState <= 0x3F, dState <= 0xFF else { throw DecodeFailure() }

        var literalsLeft = header.literalCount
        var pendingLiterals: UInt32 = 0
        var pendingLiteralCount = 0
        var distance: UInt32 = 0
        for _ in 0..<header.matchCount {
            if lmdBits.bitCount < 56 { try lmdBits.refill(from: source) }
            let literalLength = lmdBits.decodeValue(state: &lState, table: tables.l)
            let matchLength = lmdBits.decodeValue(state: &mState, table: tables.m)
            let newDistance = lmdBits.decodeValue(state: &dState, table: tables.d)
            if newDistance != 0 { distance = newDistance }
            guard lState <= 0x3F, mState <= 0x3F, dState <= 0xFF else { throw DecodeFailure() }

            for _ in 0..<literalLength {
                if pendingLiteralCount == 0 {
                    guard literalsLeft >= 4 else { throw DecodeFailure() }
                    literalsLeft -= 4
                    if literalBits.bitCount <= 55 { try literalBits.refill(from: source) }
                    pendingLiterals = 0
                    for lane in 0..<4 {
                        // States stay below 1024 by construction of the tables.
                        guard Int(literalStates[lane]) < LZFSEConstants.literalStateCount else {
                            throw DecodeFailure()
                        }
                        let entry = tables.literal[Int(literalStates[lane])]
                        let bits = literalBits.take(Int(entry.bits))
                        literalStates[lane] = UInt16(truncatingIfNeeded: bits &+ UInt32(entry.delta))
                        pendingLiterals |= UInt32(entry.symbol) << UInt32(8 * lane)
                    }
                    pendingLiteralCount = 4
                }
                try output.append(UInt8(truncatingIfNeeded: pendingLiterals))
                pendingLiterals >>= 8
                pendingLiteralCount -= 1
            }
            try output.appendMatch(length: matchLength, distance: distance)
        }
        return offset + Int(UInt32(truncatingIfNeeded: headerSize + Int(header.payloadByteCount)))
    }
}
