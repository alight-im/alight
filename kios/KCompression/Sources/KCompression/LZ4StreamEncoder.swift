/// The platform's LZ4 frame stream encoder (`compression_stream` with
/// `COMPRESSION_LZ4`, `_lz4_stream_process`), call for call.
///
/// Input is gathered into 64 KiB blocks. A block is encoded when it is full,
/// or when a call carries FINALIZE (then whatever is gathered, even
/// nothing, so an empty stream is one empty stored block). Blocks share one
/// LZ4 hash table: the previous block stays in front of the current one,
/// so matches reach back into it, and from the third block on every
/// recorded position is moved down by 64 KiB (wrapping) before the block is
/// encoded. A block is written compressed (`bv41`, its size, the payload
/// size, the payload) when the payload is smaller than the block, else
/// stored (`bv4-`, its size, the bytes). Headers and bodies drain into the
/// destination as room allows; the next block starts only when a later call
/// brings input. A FINALIZE call that finds no input after a drained block
/// writes `bv4$` and ends. After the end, a call with input is an error.
final class LZ4StreamEncoder {
    enum Result {
        case ok
        case end
        case error
    }

    private enum Phase {
        case filling
        case header
        case compressedBody
        case storedBody
        case blockDone
        case finished
        case failed
    }

    private static let blockSize = 0x10000
    private static let payloadCapacity = 0x20080
    private static let compressedMagic: UInt32 = 0x3134_7662
    private static let storedMagic: UInt32 = 0x2d34_7662
    private static let endMagic: UInt32 = 0x2434_7662

    private var phase = Phase.filling
    /// Whether a block has been encoded, so the window holds a previous block.
    private var isChained = false
    private var sequenceEncoder = LZ4SequenceEncoder()
    /// The previous block (first 64 KiB) followed by the current block.
    private var window = [UInt8](repeating: 0, count: 2 * LZ4StreamEncoder.blockSize + 8)
    private var fill = 0
    private var header: [UInt8] = []
    private var headerOffset = 0
    private var payload: [UInt8] = []
    private var bodyOffset = 0

    /// Encodes from `nextIn` into `nextOut`, advancing both and reducing the
    /// available counts by what was consumed and produced.
    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>,
        finalize: Bool
    ) -> Result {
        let blockSize = Self.blockSize
        while true {
            switch phase {
            case .filling:
                let take = min(availableIn, blockSize - fill)
                window.withUnsafeMutableBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    (base + blockSize + fill).update(from: nextIn, count: take)
                }
                nextIn += take
                availableIn -= take
                fill += take
                guard finalize || fill >= blockSize else { return .ok }
                encodeBlock()
            case .header:
                drain(header, from: &headerOffset, availableOut: &availableOut, nextOut: &nextOut)
                guard headerOffset == header.count else { return .ok }
                switch Self.magic(of: header) {
                case Self.endMagic: phase = .finished
                case Self.compressedMagic: phase = .compressedBody
                default: phase = .storedBody
                }
            case .compressedBody:
                drain(payload, from: &bodyOffset, availableOut: &availableOut, nextOut: &nextOut)
                guard bodyOffset == payload.count else { return .ok }
                phase = .blockDone
            case .storedBody:
                let count = min(availableOut, fill - bodyOffset)
                window.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    nextOut.update(from: base + blockSize + bodyOffset, count: count)
                }
                nextOut += count
                availableOut -= count
                bodyOffset += count
                guard bodyOffset == fill else { return .ok }
                phase = .blockDone
            case .blockDone:
                if availableIn == 0 {
                    guard finalize else { return .ok }
                    header = Self.littleEndianBytes(Self.endMagic)
                    headerOffset = 0
                    phase = .header
                } else {
                    window.withUnsafeMutableBufferPointer { buffer in
                        guard let base = buffer.baseAddress else { return }
                        base.update(from: base + blockSize, count: blockSize)
                    }
                    fill = 0
                    if isChained { sequenceEncoder.shiftPositions(down: UInt32(blockSize)) }
                    isChained = true
                    phase = .filling
                }
            case .finished:
                guard availableIn == 0 else {
                    phase = .failed
                    return .error
                }
                return .end
            case .failed:
                return .error
            }
        }
    }

    /// Encodes the gathered block and queues its header and body.
    private func encodeBlock() {
        let blockSize = Self.blockSize
        var encoded: [UInt8] = []
        encoded.reserveCapacity(Self.payloadCapacity)
        let count = fill
        let base = isChained ? 0 : blockSize
        window.withUnsafeBufferPointer { buffer in
            _ = sequenceEncoder.encode(
                buffer, base: base, start: blockSize, count: count, appendingTo: &encoded,
                capacity: Self.payloadCapacity, emitsFinalLiterals: true)
        }
        if count > encoded.count {
            header = Self.littleEndianBytes(Self.compressedMagic) + Self.littleEndianBytes(UInt32(count))
                + Self.littleEndianBytes(UInt32(encoded.count))
            payload = encoded
        } else {
            header = Self.littleEndianBytes(Self.storedMagic) + Self.littleEndianBytes(UInt32(count))
            payload = []
        }
        headerOffset = 0
        bodyOffset = 0
        phase = .header
    }

    private func drain(
        _ bytes: [UInt8], from offset: inout Int,
        availableOut: inout Int, nextOut: inout UnsafeMutablePointer<UInt8>
    ) {
        let count = min(availableOut, bytes.count - offset)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            nextOut.update(from: base + offset, count: count)
        }
        nextOut += count
        availableOut -= count
        offset += count
    }

    private static func magic(of header: [UInt8]) -> UInt32 {
        header.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleEndianBytes(_ value: UInt32) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}
