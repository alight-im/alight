import Foundation

/// The platform's incremental LZFSE decoder (`lzfseStreamDecode` driving `lzfseDecode`),
/// reproduced from libcompression so each call consumes, produces and reports what the platform
/// does. `lzfseDecode` is the open-source `lzfse_decode` state machine (`lzfse_decode_base.c`,
/// `lzfse_fse.h`) with the platform's LZVN decoder for `bvxn` blocks, whose undefined opcodes and
/// bad distances fail the stream, and a literal limit per variant (15000 for 0x891).
///
/// `decodeBuffer` runs the same `lzfseDecode` once over a whole buffer, as `lzfse_decode_buffer`
/// does for `compression_decode_buffer`.
final class LZFSEStreamDecoder {
    enum Result {
        case ok
        case end
        case error
    }

    private enum DecodeStatus {
        case ok
        case sourceEmpty
        case destinationFull
        case error
    }

    private static let bufferSize = 0xC0000
    private static let inputSlideThreshold = 0x60000
    private static let outputSlideThreshold = 0x60000
    private static let history = 0x40000

    private static let endOfStreamMagic: UInt32 = 0x2478_7662
    private static let uncompressedMagic: UInt32 = 0x2D78_7662
    private static let compressedV1Magic: UInt32 = 0x3178_7662
    private static let compressedV2Magic: UInt32 = 0x3278_7662
    private static let compressedLZVNMagic: UInt32 = 0x6E78_7662

    private static let literalsPerBlock = 40_000
    private static let matchesPerBlock = 10_000
    private static let lExtraBits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 8]
    private static let lBaseValues: [Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 20, 28, 60]
    private static let mExtraBits: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 8, 11]
    private static let mBaseValues: [Int32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 24, 56, 312]
    private static let dExtraBits: [UInt8] = (0..<64).map { (index: Int) -> UInt8 in index < 4 ? 0 : UInt8((index - 4) / 4 + 1) }
    private static let dBaseValues: [Int32] = [
        0, 1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 28, 36, 44, 52, 60, 76, 92, 108, 124, 156, 188, 220, 252, 316, 380,
        444, 508, 636, 764, 892, 1020, 1276, 1532, 1788, 2044, 2556, 3068, 3580, 4092, 5116, 6140, 7164, 8188, 10236,
        12284, 14332, 16380, 20476, 24572, 28668, 32764, 40956, 49148, 57340, 65532, 81916, 98300, 114684, 131068,
        163836, 196604, 229372,
    ]
    private static let freqBitCounts: [Int] = [
        2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14, 2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14,
    ]
    private static let freqValues: [Int] = [
        0, 2, 1, 4, 0, 3, 1, -1, 0, 2, 1, 5, 0, 3, 1, -1, 0, 2, 1, 6, 0, 3, 1, -1, 0, 2, 1, 7, 0, 3, 1, -1,
    ]

    /// An FSE value decoder entry (`fse_value_decoder_entry`).
    private struct ValueEntry {
        var totalBits: UInt8 = 0
        var valueBits: UInt8 = 0
        var delta: Int16 = 0
        var base: Int32 = 0
    }

    /// An FSE input stream read backwards (`fse_in_stream64`).
    ///
    /// The low `bitCount` bits of `accumulator` are the bits not yet pulled; the bits above them
    /// are spent and ignored. A flush leaves 56 to 63 bits, and the pulls between two flushes
    /// take at most 54 (four literals of up to 10 bits, or an L, M and D of up to 14, 17 and 23),
    /// so `bitCount` stays within 0..<64 and the shifts below never reach the word size.
    private struct BitStream {
        var accumulator: UInt64 = 0
        var bitCount: Int32 = 0

        /// `fse_in_checked_init64`: `position` moves down to the bytes loaded.
        mutating func initialize(
            _ base: UnsafePointer<UInt8>, bits n: Int32, position: inout Int, lowerBound: Int
        ) -> Bool {
            if n != 0 {
                if position < lowerBound + 8 { return false }
                position -= 8
                accumulator = UInt64(littleEndian: UnsafeRawPointer(base + position).loadUnaligned(as: UInt64.self))
                bitCount = n + 64
            } else {
                if position < lowerBound + 7 { return false }
                position -= 7
                accumulator = UInt64(littleEndian: UnsafeRawPointer(base + position).loadUnaligned(as: UInt64.self))
                    & 0x00FF_FFFF_FFFF_FFFF
                bitCount = n + 56
            }
            if bitCount < 56 || bitCount >= 64 || accumulator >> UInt64(bitCount) != 0 { return false }
            return true
        }

        /// `fse_in_checked_flush64`: tops the stream up with whole bytes to 56 bits or more.
        @inline(__always)
        mutating func flush(_ base: UnsafePointer<UInt8>, position: inout Int, lowerBound: Int) -> Bool {
            let nbits = (63 &- bitCount) & -8
            let next = position &- Int(nbits &>> 3)
            if next < lowerBound { return false }
            position = next
            let incoming = UInt64(littleEndian: UnsafeRawPointer(base + next).loadUnaligned(as: UInt64.self))
            let shift = UInt64(truncatingIfNeeded: nbits)
            accumulator = (accumulator &<< shift) | (incoming & ((1 &<< shift) &- 1))
            bitCount &+= nbits
            return true
        }

        /// The next `n` bits (at most 32). Only the count moves, so one pull does not wait for
        /// the one before it beyond a subtraction.
        @inline(__always)
        mutating func pull(_ n: Int32) -> UInt64 {
            bitCount &-= n
            return (accumulator &>> UInt64(truncatingIfNeeded: bitCount)) & ((1 &<< UInt64(truncatingIfNeeded: n)) &- 1)
        }
    }

    /// `lzfse_compressed_block_header_v1` fields the decoder uses.
    private struct BlockHeader {
        var magic: UInt32 = 0
        var rawBytes: UInt32 = 0
        var literals: UInt32 = 0
        var matches: UInt32 = 0
        var literalPayloadBytes: UInt32 = 0
        var lmdPayloadBytes: UInt32 = 0
        var literalBits: Int32 = 0
        var literalStates: [UInt16] = [0, 0, 0, 0]
        var lmdBits: Int32 = 0
        var lState: UInt16 = 0
        var mState: UInt16 = 0
        var dState: UInt16 = 0
        var lFreq = [UInt16](repeating: 0, count: 20)
        var mFreq = [UInt16](repeating: 0, count: 20)
        var dFreq = [UInt16](repeating: 0, count: 64)
        var literalFreq = [UInt16](repeating: 0, count: 256)
    }

    /// Where a decoder's bytes live.
    private enum Storage {
        /// One zero-filled allocation from `ZeroedBufferPool`: input at offset 0, output at `dstBegin`.
        case pooled
        /// One `malloc` allocation laid out the same way.
        case allocated
        /// The caller's own source and destination, which the decoder neither owns nor frees.
        case callerBuffers
    }

    /// The decoder's own buffer, input at offset 0 and output at `dstBegin`, which stream decoding
    /// and LZVN blocks work in. With `Storage.callerBuffers` it is the destination and unused.
    private let base: UnsafeMutablePointer<UInt8>
    /// The memory `src` offsets index: `base`, or the caller's source.
    private let input: UnsafePointer<UInt8>
    /// The memory `dst` offsets index: `base`, or the caller's destination.
    private let output: UnsafeMutablePointer<UInt8>
    private let literalLimit: Int
    // `lzfse_decoder_state`, as offsets into `input` and `output`.
    private var src = 0
    private let srcBegin = 0
    private var srcEnd = 0
    private var dst: Int
    private let dstBegin: Int
    private let dstEnd: Int
    private var decoderEndOfStream = false
    private var blockMagic: UInt32 = 0
    // Compressed block state.
    private var lmdPayloadBytes = 0
    private var matchesLeft: UInt32 = 0
    private var currentLiteral = 0
    private var lValue: Int32 = 0
    private var mValue: Int32 = 0
    private var dValue: Int32 = 0
    private var lmdStream = BitStream()
    private var lmdInBuffer = 0
    private var lState: UInt16 = 0
    private var mState: UInt16 = 0
    private var dState: UInt16 = 0
    // Decoding tables and the block's literals, owned by the decoder; entries a block's table does
    // not reach keep earlier blocks' values, as the platform's do.
    private let lDecoder = UnsafeMutablePointer<ValueEntry>.allocate(capacity: 64)
    private let mDecoder = UnsafeMutablePointer<ValueEntry>.allocate(capacity: 64)
    private let dDecoder = UnsafeMutablePointer<ValueEntry>.allocate(capacity: 256)
    private let literalDecoder = UnsafeMutablePointer<Int32>.allocate(capacity: 1024)
    private let literals = UnsafeMutablePointer<UInt8>.allocate(capacity: LZFSEStreamDecoder.literalsPerBlock + 64)
    private let storage: Storage
    /// The furthest input byte ever stored, for returning a pooled buffer.
    private var inputHighWater = 0
    // LZVN and uncompressed block state.
    private var lzvnRawBytes: UInt32 = 0
    private var lzvnPayloadBytes: UInt32 = 0
    private var lzvnPreviousDistance: UInt32 = 0
    private var uncompressedRawBytes: UInt32 = 0
    // Stream state.
    private var emitted: Int
    /// The furthest output offset an LZVN block wrote, possibly past `dst` (see `LZVNOpcodeDecoder.written`).
    private var outputWritten = 0
    private var endOfStream = false
    private var done = false

    /// A decoder for stream value 0x801, 0x802 or 0x891.
    convenience init(algorithm: UInt32) {
        self.init(algorithm: algorithm, sourceCapacity: Self.bufferSize, destinationCapacity: Self.bufferSize, pooled: true)!
    }

    /// Lays out `sourceCapacity` input bytes followed by `destinationCapacity` output bytes in one
    /// allocation, or returns `nil` when it fails. A stream decoder's buffer is zero-filled and
    /// recycled through `ZeroedBufferPool`; a buffer decode's is plain memory, since decoding
    /// reads only input bytes and output it wrote.
    private init?(algorithm: UInt32, sourceCapacity: Int, destinationCapacity: Int, pooled: Bool) {
        literalLimit = algorithm == 0x891 ? 15_000 : 40_000
        let size = sourceCapacity + destinationCapacity + 16
        guard let memory = pooled ? ZeroedBufferPool.shared.take(size: size) : malloc(size) else { return nil }
        base = memory.bindMemory(to: UInt8.self, capacity: size)
        input = UnsafePointer(base)
        output = base
        storage = pooled ? .pooled : .allocated
        dstBegin = sourceCapacity
        dst = sourceCapacity
        dstEnd = sourceCapacity + destinationCapacity
        emitted = sourceCapacity
        initializeTables()
    }

    /// A decoder that reads `source` and writes `destination` where they are. It must not meet
    /// an LZVN block, which works in the one-buffer layout (see `holdsNoLZVNBlock`).
    private init(
        algorithm: UInt32, source: UnsafePointer<UInt8>, count: Int, destination: UnsafeMutablePointer<UInt8>, capacity: Int
    ) {
        literalLimit = algorithm == 0x891 ? 15_000 : 40_000
        base = destination
        input = source
        output = destination
        storage = .callerBuffers
        srcEnd = count
        dstBegin = 0
        dst = 0
        dstEnd = capacity
        emitted = 0
        initializeTables()
    }

    private func initializeTables() {
        lDecoder.initialize(repeating: ValueEntry(), count: 64)
        mDecoder.initialize(repeating: ValueEntry(), count: 64)
        dDecoder.initialize(repeating: ValueEntry(), count: 256)
        literalDecoder.initialize(repeating: 0, count: 1024)
        literals.initialize(repeating: 0, count: Self.literalsPerBlock + 64)
    }

    deinit {
        switch storage {
        case .pooled:
            // Writes stay below the input high-water mark and, in the output region, at most 64
            // bytes past the furthest decoded or LZVN-written byte.
            let outputEnd = Swift.max(dst, outputWritten) + 64
            ZeroedBufferPool.shared.give(
                UnsafeMutableRawPointer(base), size: dstEnd + 16,
                dirty: [0..<(inputHighWater + 16), dstBegin..<outputEnd])
        case .allocated:
            free(base)
        case .callerBuffers:
            break
        }
        lDecoder.deallocate()
        mDecoder.deallocate()
        dDecoder.deallocate()
        literalDecoder.deallocate()
        literals.deallocate()
    }

    /// `lzfse_decode_buffer`: decodes `source` into `destination` in one `lzfseDecode` call.
    ///
    /// Returns the decoded size when the end-of-stream block is reached, all of `capacity` when the
    /// decoder reports a full destination (the platform treats that as success, even when an LZVN
    /// block stopped short of the end), and 0 when the input ends early or is invalid. `algorithm` 0x891 limits blocks to 15000 literals; every other
    /// value, 0x8A1 included, to 40000.
    static func decodeBuffer(
        _ source: UnsafePointer<UInt8>, count: Int, into destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        algorithm: UInt32
    ) -> Int {
        if holdsNoLZVNBlock(source, count: count) {
            // Blocks decode straight into the destination. Their copies stay inside it and run at
            // most 32 bytes past the bytes decoded so far, which are scratch to the caller unless
            // decoding goes on to cover them: a full destination is covered to its last byte.
            let decoder = LZFSEStreamDecoder(
                algorithm: algorithm, source: source, count: count, destination: destination, capacity: capacity)
            switch decoder.decode() {
            case .ok: return decoder.dst
            case .destinationFull: return capacity
            case .sourceEmpty, .error: return 0
            }
        }
        guard
            let decoder = LZFSEStreamDecoder(
                algorithm: algorithm, sourceCapacity: count, destinationCapacity: capacity, pooled: false)
        else { return 0 }
        decoder.base.update(from: source, count: count)
        decoder.srcEnd = count
        let status = decoder.decode()
        guard status == .ok || status == .destinationFull else { return 0 }
        // Only the bytes decoded reach the destination, including those of an LZVN opcode rolled
        // back on truncated input. A full destination is reported even when an LZVN block stopped
        // short of it, leaving the rest of the caller's bytes as they were.
        let written = Swift.min(Swift.max(decoder.dst, decoder.outputWritten), decoder.dstEnd) - decoder.dstBegin
        destination.update(from: decoder.base + decoder.dstBegin, count: written)
        return status == .ok ? written : capacity
    }

    /// Whether the blocks of `source`, followed header to header, reach the end-of-stream block
    /// through uncompressed and `bvx1`/`bvx2` blocks only, all wholly present.
    ///
    /// The decoder walks the same chain, so such a stream never brings it to an LZVN block,
    /// whose decoder reads and writes one buffer holding the input below the output. Any other
    /// stream (an LZVN block, an unknown magic, a block cut short) is left to that layout.
    private static func holdsNoLZVNBlock(_ source: UnsafePointer<UInt8>, count: Int) -> Bool {
        func word(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: UnsafeRawPointer(source + offset).loadUnaligned(as: UInt32.self))
        }
        func quad(_ offset: Int) -> UInt64 {
            UInt64(littleEndian: UnsafeRawPointer(source + offset).loadUnaligned(as: UInt64.self))
        }
        var offset = 0
        while count - offset >= 4 {
            let size: Int
            switch word(offset) {
            case endOfStreamMagic:
                return true
            case uncompressedMagic:
                guard count - offset >= 8 else { return false }
                size = 8 + Int(word(offset + 4))
            case compressedV1Magic:
                guard count - offset >= 772 else { return false }
                size = 772 + Int(word(offset + 20)) + Int(word(offset + 24))
            case compressedV2Magic:
                guard count - offset >= 32 else { return false }
                size = Int(field(quad(offset + 24), 0, 32)) + Int(field(quad(offset + 8), 20, 20))
                    + Int(field(quad(offset + 16), 40, 20))
            default:
                return false
            }
            guard size <= count - offset else { return false }
            offset += size
        }
        return false
    }

    /// Decodes the first `count` bytes of a stream, or all of it when it is shorter.
    ///
    /// Returns the whole output when the end-of-stream block is reached within `count` bytes, and
    /// the first `count` bytes when the decoder produced them and stopped for lack of room. The
    /// input those bytes do not need is not read, so the cost follows `count`, not the length of
    /// the stream. Returns nil for anything else (input that ends early, damaged data the decoder
    /// refuses, a block that stopped short of the room it had), leaving the caller to classify
    /// the failure. Blocks hold up to 40000 literals.
    static func decodeLeadingBytes(_ source: UnsafeBufferPointer<UInt8>, count: Int) -> [UInt8]? {
        // One byte of room past the count tells a stream that ends at the count from one that goes on.
        guard let sourceBase = source.baseAddress, count > 0,
            let decoder = LZFSEStreamDecoder(
                algorithm: 0x801, sourceCapacity: source.count, destinationCapacity: count + 1, pooled: false)
        else { return nil }
        decoder.base.update(from: sourceBase, count: source.count)
        decoder.srcEnd = source.count
        let written: Int
        switch decoder.decode() {
        case .ok:
            written = Swift.min(Swift.min(Swift.max(decoder.dst, decoder.outputWritten), decoder.dstEnd) - decoder.dstBegin, count)
        case .destinationFull:
            // Only a destination filled to its last byte holds the stream's first `count` bytes.
            guard decoder.dst == decoder.dstEnd else { return nil }
            written = count
        default:
            return nil
        }
        return Array(UnsafeBufferPointer(start: decoder.base + decoder.dstBegin, count: written))
    }

    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>, finalize: Bool
    ) -> Result {
        while true {
            let taken = min(availableIn, Self.bufferSize - srcEnd)
            if taken > 0 {
                (base + srcEnd).update(from: nextIn, count: taken)
                srcEnd += taken
                inputHighWater = max(inputHighWater, srcEnd)
                nextIn += taken
                availableIn -= taken
            }
            if emitted >= dstBegin + Self.outputSlideThreshold {
                let keepFrom = max(min(emitted, dst - Self.history), dstBegin)
                if keepFrom > dstBegin {
                    let count = dst - keepFrom
                    if count != 0 { (base + dstBegin).update(from: base + keepFrom, count: count) }
                    emitted -= keepFrom - dstBegin
                    dst -= keepFrom - dstBegin
                }
            }
            if !endOfStream && dst < dstEnd {
                switch decode() {
                case .sourceEmpty:
                    if finalize && availableIn == 0 { return .error }
                case .error:
                    return .error
                case .ok, .destinationFull:
                    break
                }
                if decoderEndOfStream { endOfStream = true }
            }
            if done { return .end }
            let copied = min(availableOut, dst - emitted)
            if copied > 0 {
                nextOut.update(from: base + emitted, count: copied)
                emitted += copied
                nextOut += copied
                availableOut -= copied
            }
            if endOfStream && emitted == dst {
                done = true
                return .end
            }
            if src >= Self.inputSlideThreshold {
                let count = srcEnd - src
                if count >= 1 { base.update(from: base + src, count: count) }
                src = 0
                srcEnd = count
            }
            if copied != 0 || taken != 0 { continue }
            return .ok
        }
    }

    // MARK: Block decoding (`lzfse_decode`)

    private func load32(_ offset: Int) -> UInt32 {
        UInt32(littleEndian: UnsafeRawPointer(input + offset).loadUnaligned(as: UInt32.self))
    }

    private func load64(_ offset: Int) -> UInt64 {
        UInt64(littleEndian: UnsafeRawPointer(input + offset).loadUnaligned(as: UInt64.self))
    }

    private static func field(_ v: UInt64, _ offset: Int, _ bits: Int) -> UInt32 {
        bits == 32 ? UInt32(truncatingIfNeeded: v >> UInt64(offset))
            : UInt32(truncatingIfNeeded: (v >> UInt64(offset)) & ((1 << UInt64(bits)) - 1))
    }

    /// Unpacks a `bvx2` header at `offset` (`lzfse_decode_v1`).
    private func decodeV2Header(at offset: Int, size headerSize: Int) -> BlockHeader? {
        var header = BlockHeader()
        let v0 = load64(offset + 8)
        let v1 = load64(offset + 16)
        let v2 = load64(offset + 24)
        header.magic = Self.compressedV1Magic
        header.rawBytes = load32(offset + 4)
        header.literals = Self.field(v0, 0, 20)
        header.literalPayloadBytes = Self.field(v0, 20, 20)
        header.literalBits = Int32(Self.field(v0, 60, 3)) - 7
        header.literalStates = (0..<4).map { UInt16(Self.field(v1, $0 * 10, 10)) }
        header.matches = Self.field(v0, 40, 20)
        header.lmdPayloadBytes = Self.field(v1, 40, 20)
        header.lmdBits = Int32(Self.field(v1, 60, 3)) - 7
        header.lState = UInt16(Self.field(v2, 32, 10))
        header.mState = UInt16(Self.field(v2, 42, 10))
        header.dState = UInt16(Self.field(v2, 52, 10))
        var position = offset + 32
        let end = offset + headerSize
        if end == position { return header }
        var accumulator: UInt32 = 0
        var accumulatorBits = 0
        var frequencies = [UInt16](repeating: 0, count: 360)
        for i in 0..<360 {
            while position < end && accumulatorBits + 8 <= 32 {
                accumulator |= UInt32(input[position]) << UInt32(accumulatorBits)
                accumulatorBits += 8
                position += 1
            }
            let low = Int(accumulator & 31)
            let nbits = Self.freqBitCounts[low]
            let value: Int
            if nbits == 8 {
                value = 8 + Int((accumulator >> 4) & 0xF)
            } else if nbits == 14 {
                value = 24 + Int((accumulator >> 4) & 0x3FF)
            } else {
                value = Self.freqValues[low]
            }
            frequencies[i] = UInt16(truncatingIfNeeded: value)
            if nbits > accumulatorBits { return nil }
            accumulator >>= UInt32(nbits)
            accumulatorBits -= nbits
        }
        if accumulatorBits >= 8 || position != end { return nil }
        header.lFreq = Array(frequencies[0..<20])
        header.mFreq = Array(frequencies[20..<40])
        header.dFreq = Array(frequencies[40..<104])
        header.literalFreq = Array(frequencies[104..<360])
        return header
    }

    /// Reads a `bvx1` header, whose frequency tables are stored raw.
    private func readV1Header(at offset: Int) -> BlockHeader {
        var header = BlockHeader()
        func u16(_ at: Int) -> UInt16 { UInt16(input[offset + at]) | UInt16(input[offset + at + 1]) << 8 }
        header.magic = load32(offset)
        header.rawBytes = load32(offset + 4)
        header.literals = load32(offset + 12)
        header.matches = load32(offset + 16)
        header.literalPayloadBytes = load32(offset + 20)
        header.lmdPayloadBytes = load32(offset + 24)
        header.literalBits = Int32(bitPattern: load32(offset + 28))
        header.literalStates = (0..<4).map { u16(32 + 2 * $0) }
        header.lmdBits = Int32(bitPattern: load32(offset + 40))
        header.lState = u16(44)
        header.mState = u16(46)
        header.dState = u16(48)
        header.lFreq = (0..<20).map { u16(50 + 2 * $0) }
        header.mFreq = (0..<20).map { u16(90 + 2 * $0) }
        header.dFreq = (0..<64).map { u16(130 + 2 * $0) }
        header.literalFreq = (0..<256).map { u16(258 + 2 * $0) }
        return header
    }

    private func headerIsValid(_ header: BlockHeader) -> Bool {
        func sum(_ f: [UInt16]) -> Int { f.reduce(0) { $0 + Int($1) } }
        return header.magic == Self.compressedV1Magic && Int(header.literals) <= Self.literalsPerBlock
            && Int(header.matches) <= Self.matchesPerBlock && header.literalStates.allSatisfy { $0 < 1024 }
            && header.lState < 64 && header.mState < 64 && header.dState < 256 && sum(header.lFreq) <= 64
            && sum(header.mFreq) <= 64 && sum(header.dFreq) <= 256 && sum(header.literalFreq) <= 1024
            && Int(header.literals) <= literalLimit
    }

    /// `fse_init_decoder_table`; entries past the frequencies keep earlier blocks' values.
    private static func initDecoderTable(_ table: UnsafeMutablePointer<Int32>, states: Int, frequencies: [UInt16]) {
        let nClz = UInt32(states).leadingZeroBitCount
        var t = 0
        var sum = 0
        for (symbol, frequency) in frequencies.enumerated() where frequency != 0 {
            let f = Int(frequency)
            sum += f
            if sum > states { return }
            let k = UInt32(f).leadingZeroBitCount - nClz
            let j0 = ((2 * states) >> k) - f
            for j in 0..<f {
                let bits: Int
                let delta: Int
                if j < j0 {
                    bits = k
                    delta = ((f + j) << k) - states
                } else {
                    bits = k - 1
                    delta = (j - j0) << (k - 1)
                }
                let packed = UInt32(UInt8(truncatingIfNeeded: bits)) | UInt32(UInt8(symbol)) << 8
                    | UInt32(UInt16(truncatingIfNeeded: delta)) << 16
                table[t] = Int32(bitPattern: packed)
                t += 1
            }
        }
    }

    /// `fse_init_value_decoder_table`.
    private static func initValueTable(
        _ table: UnsafeMutablePointer<ValueEntry>, capacity: Int, states: Int, frequencies: [UInt16],
        extraBits: [UInt8], baseValues: [Int32]
    ) {
        let nClz = UInt32(states).leadingZeroBitCount
        var t = 0
        for (symbol, frequency) in frequencies.enumerated() where frequency != 0 {
            let f = Int(frequency)
            let k = UInt32(f).leadingZeroBitCount - nClz
            let j0 = ((2 * states) >> k) - f
            for j in 0..<f {
                var entry = ValueEntry(valueBits: extraBits[symbol], base: baseValues[symbol])
                if j < j0 {
                    entry.totalBits = UInt8(truncatingIfNeeded: k + Int(entry.valueBits))
                    entry.delta = Int16(truncatingIfNeeded: ((f + j) << k) - states)
                } else {
                    entry.totalBits = UInt8(truncatingIfNeeded: k - 1 + Int(entry.valueBits))
                    entry.delta = Int16(truncatingIfNeeded: (j - j0) << (k - 1))
                }
                if t < capacity { table[t] = entry }
                t += 1
            }
        }
    }

    @inline(__always)
    private static func decodeLiteral(_ state: inout UInt16, _ table: UnsafePointer<Int32>, _ stream: inout BitStream) -> UInt8 {
        let e = table[Int(state)]
        let pulled = stream.pull(e & 0xFF)
        state = UInt16(truncatingIfNeeded: Int(e >> 16)) &+ UInt16(truncatingIfNeeded: pulled)
        return UInt8(truncatingIfNeeded: e >> 8)
    }

    @inline(__always)
    private static func decodeValue(_ state: inout UInt16, _ table: UnsafePointer<ValueEntry>, _ stream: inout BitStream) -> Int32 {
        let entry = table[Int(state)]
        let bits = UInt32(truncatingIfNeeded: stream.pull(Int32(entry.totalBits)))
        let valueBits = UInt32(entry.valueBits)
        state = UInt16(truncatingIfNeeded: Int(entry.delta) &+ Int(bits &>> valueBits))
        return entry.base &+ Int32(bitPattern: bits & ((1 &<< valueBits) &- 1))
    }

    private func decode() -> DecodeStatus {
        while true {
            switch blockMagic {
            case 0:
                if src + 4 > srcEnd { return .sourceEmpty }
                let magic = load32(src)
                if magic == Self.endOfStreamMagic {
                    src += 4
                    decoderEndOfStream = true
                    return .ok
                }
                if magic == Self.uncompressedMagic {
                    if src + 8 > srcEnd { return .sourceEmpty }
                    uncompressedRawBytes = load32(src + 4)
                    src += 8
                    blockMagic = magic
                    continue
                }
                if magic == Self.compressedLZVNMagic {
                    if src + 12 > srcEnd { return .sourceEmpty }
                    lzvnRawBytes = load32(src + 4)
                    lzvnPayloadBytes = load32(src + 8)
                    lzvnPreviousDistance = 0
                    src += 12
                    blockMagic = magic
                    continue
                }
                if magic == Self.compressedV1Magic || magic == Self.compressedV2Magic {
                    let header: BlockHeader
                    let headerSize: Int
                    if magic == Self.compressedV2Magic {
                        if src + 32 > srcEnd { return .sourceEmpty }
                        headerSize = Int(Self.field(load64(src + 24), 0, 32))
                        if src + headerSize > srcEnd { return .sourceEmpty }
                        guard let decoded = decodeV2Header(at: src, size: headerSize) else { return .error }
                        header = decoded
                    } else {
                        if src + 772 > srcEnd { return .sourceEmpty }
                        header = readV1Header(at: src)
                        headerSize = 772
                    }
                    if src + headerSize + Int(header.literalPayloadBytes) + Int(header.lmdPayloadBytes) > srcEnd {
                        return .sourceEmpty
                    }
                    guard headerIsValid(header) else { return .error }
                    src += headerSize
                    lmdPayloadBytes = Int(header.lmdPayloadBytes)
                    matchesLeft = header.matches
                    Self.initDecoderTable(literalDecoder, states: 1024, frequencies: header.literalFreq)
                    Self.initValueTable(
                        lDecoder, capacity: 64, states: 64, frequencies: header.lFreq, extraBits: Self.lExtraBits,
                        baseValues: Self.lBaseValues)
                    Self.initValueTable(
                        mDecoder, capacity: 64, states: 64, frequencies: header.mFreq, extraBits: Self.mExtraBits,
                        baseValues: Self.mBaseValues)
                    Self.initValueTable(
                        dDecoder, capacity: 256, states: 256, frequencies: header.dFreq, extraBits: Self.dExtraBits,
                        baseValues: Self.dBaseValues)
                    src += Int(header.literalPayloadBytes)
                    var position = src
                    var stream = BitStream()
                    if !stream.initialize(input, bits: header.literalBits, position: &position, lowerBound: srcBegin) {
                        return .error
                    }
                    var state0 = header.literalStates[0]
                    var state1 = header.literalStates[1]
                    var state2 = header.literalStates[2]
                    var state3 = header.literalStates[3]
                    let table = UnsafePointer(literalDecoder)
                    var i = 0
                    while i < Int(header.literals) {
                        if !stream.flush(input, position: &position, lowerBound: srcBegin) { return .error }
                        literals[i] = Self.decodeLiteral(&state0, table, &stream)
                        literals[i &+ 1] = Self.decodeLiteral(&state1, table, &stream)
                        literals[i &+ 2] = Self.decodeLiteral(&state2, table, &stream)
                        literals[i &+ 3] = Self.decodeLiteral(&state3, table, &stream)
                        i &+= 4
                    }
                    currentLiteral = 0
                    var lmdPosition = src + Int(header.lmdPayloadBytes)
                    var lmd = BitStream()
                    if !lmd.initialize(input, bits: header.lmdBits, position: &lmdPosition, lowerBound: src) {
                        return .error
                    }
                    lState = header.lState
                    mState = header.mState
                    dState = header.dState
                    lmdInBuffer = lmdPosition - src
                    lValue = 0
                    mValue = 0
                    dValue = -1
                    lmdStream = lmd
                    blockMagic = magic
                    continue
                }
                return .error
            case Self.uncompressedMagic:
                var copySize = Int(uncompressedRawBytes)
                if copySize == 0 {
                    blockMagic = 0
                    continue
                }
                if srcEnd <= src { return .sourceEmpty }
                copySize = min(copySize, srcEnd - src)
                if dstEnd <= dst { return .destinationFull }
                copySize = min(copySize, dstEnd - dst)
                (output + dst).update(from: input + src, count: copySize)
                src += copySize
                dst += copySize
                uncompressedRawBytes -= UInt32(copySize)
            case Self.compressedV1Magic, Self.compressedV2Magic:
                if srcEnd <= src || lmdPayloadBytes > srcEnd - src { return .sourceEmpty }
                let status = decodeLMD()
                if status != .ok { return status }
                blockMagic = 0
                src += lmdPayloadBytes
            case Self.compressedLZVNMagic:
                // The opcode decoder needs the one-buffer layout; `holdsNoLZVNBlock` keeps LZVN
                // blocks away from a decoder working in the caller's buffers.
                if storage == .callerBuffers { return .error }
                if lzvnPayloadBytes > 0 && srcEnd <= src { return .sourceEmpty }
                var lzvn = LZVNOpcodeDecoder()
                lzvn.src = src
                lzvn.srcEnd = srcEnd - src > Int(lzvnPayloadBytes) ? src + Int(lzvnPayloadBytes) : srcEnd
                lzvn.dstBegin = dstBegin
                lzvn.dst = dst
                lzvn.dstEnd = dstEnd - dst > Int(lzvnRawBytes) ? dst + Int(lzvnRawBytes) : dstEnd
                lzvn.previousDistance = Int(lzvnPreviousDistance)
                let lzvnStatus = lzvn.decode(base)
                outputWritten = Swift.max(outputWritten, lzvn.written)
                if lzvnStatus == .invalid { return .error }
                let sourceUsed = lzvn.src - src
                let destinationUsed = lzvn.dst - dst
                if sourceUsed > Int(lzvnPayloadBytes) || destinationUsed > Int(lzvnRawBytes) { return .error }
                src = lzvn.src
                dst = lzvn.dst
                lzvnPayloadBytes -= UInt32(sourceUsed)
                lzvnRawBytes -= UInt32(destinationUsed)
                lzvnPreviousDistance = UInt32(truncatingIfNeeded: lzvn.previousDistance)
                if lzvnPayloadBytes == 0 && lzvnRawBytes == 0 && lzvn.endOfStream {
                    blockMagic = 0
                    continue
                }
                if lzvnPayloadBytes == 0 || lzvnRawBytes == 0 || lzvn.endOfStream { return .error }
                return .destinationFull
            default:
                return .error
            }
        }
    }

    /// Copies a literal run of `count` bytes in 16-byte blocks, writing at most 16 bytes past it.
    @inline(__always)
    private static func copyLiterals(_ target: UnsafeMutablePointer<UInt8>, from source: UnsafePointer<UInt8>, count: Int) {
        OverrunningCopy.copy16(from: source, to: target)
        if count > 16 { copyLiteralTail(target, from: source, count: count) }
    }

    private static func copyLiteralTail(_ target: UnsafeMutablePointer<UInt8>, from source: UnsafePointer<UInt8>, count: Int) {
        var done = 16
        repeat {
            OverrunningCopy.copy16(from: source + done, to: target + done)
            done &+= 16
        } while done < count
    }

    /// Copies a `count`-byte match from `distance` (at least 1) back, as a byte-by-byte copy would,
    /// writing at most 32 bytes past it.
    @inline(__always)
    private static func copyMatch(_ target: UnsafeMutablePointer<UInt8>, distance: Int, count: Int) {
        if distance >= 16 {
            let match = UnsafePointer(target - distance)
            OverrunningCopy.copy16(from: match, to: target)
            OverrunningCopy.copy16(from: match + 16, to: target + 16)
            if count > 32 { OverrunningCopy.copyFarMatchTail(from: match, to: target, offset: distance, length: count) }
        } else {
            OverrunningCopy.copyNearMatchHead(to: target, offset: distance)
            if count > OverrunningCopy.nearMatchHead {
                OverrunningCopy.copyNearMatchTail(to: target, offset: distance, length: count)
            }
        }
    }

    /// Executes the block's literal/match/distance symbols (`lzfse_decode_lmd`).
    private func decodeLMD() -> DecodeStatus {
        var l = lState
        var m = mState
        var d = dState
        var stream = lmdStream
        var position = src + lmdInBuffer
        var literal = currentLiteral
        var out = dst
        var symbols = matchesLeft
        var lv = lValue
        var mv = mValue
        var dv = dValue
        var remaining = dstEnd - out - 32

        func saveAndReturnFull() -> DecodeStatus {
            lValue = lv
            mValue = mv
            dValue = dv
            lState = l
            mState = m
            dState = d
            lmdStream = stream
            matchesLeft = symbols
            lmdInBuffer = position - src
            currentLiteral = literal
            dst = out
            return .destinationFull
        }

        var resume = lv != 0 || mv != 0
        while resume || symbols > 0 {
            if !resume {
                if !stream.flush(input, position: &position, lowerBound: srcBegin) { return .error }
                lv = Self.decodeValue(&l, lDecoder, &stream)
                // The platform bounds literals by the variant's limit with no slack: an L that
                // runs past it fails, though reference lzfse allows 64 more bytes.
                if literal + Int(lv) > literalLimit { return .error }
                mv = Self.decodeValue(&m, mDecoder, &stream)
                let newD = Self.decodeValue(&d, dDecoder, &stream)
                dv = newD != 0 ? newD : dv
                symbols -= 1
            }
            resume = false
            let L = Int(lv)
            let M = Int(mv)
            if Int(UInt32(bitPattern: dv)) > out + L - dstBegin { return .error }
            let D = Int(dv)
            if L + M <= remaining {
                // At least 32 bytes stay free past the match and the literal buffer has 64 bytes of
                // slack, so the literal copy may run 16 bytes long and the match copy 32.
                remaining -= L + M
                Self.copyLiterals(output + out, from: literals + literal, count: L)
                out += L
                literal += L
                Self.copyMatch(output + out, distance: D, count: M)
                out += M
            } else {
                remaining += 32
                if L <= remaining {
                    (output + out).update(from: literals + literal, count: L)
                    out += L
                    literal += L
                    remaining -= L
                    lv = 0
                } else {
                    (output + out).update(from: literals + literal, count: remaining)
                    out += remaining
                    literal += remaining
                    lv -= Int32(remaining)
                    return saveAndReturnFull()
                }
                if M <= remaining {
                    for i in 0..<M { output[out + i] = output[out + i - D] }
                    out += M
                    remaining -= M
                    mv = 0
                } else {
                    for i in 0..<remaining { output[out + i] = output[out + i - D] }
                    out += remaining
                    mv -= Int32(remaining)
                    return saveAndReturnFull()
                }
                remaining -= 32
            }
        }
        dst = out
        return .ok
    }
}
