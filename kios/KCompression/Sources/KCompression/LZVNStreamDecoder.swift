import Foundation

/// The platform's incremental LZVN decoder (`lzvnStreamDecode`), reproduced from libcompression
/// so each call consumes, produces and reports what the platform does.
///
/// Input is copied into a 256 KiB input buffer (slid down once 128 KiB of it are consumed) and
/// decoded by `LZVNOpcodeDecoder` into the 256 KiB output buffer right after it (slid down, keeping
/// 64 KiB of history, once 128 KiB have been copied out).
final class LZVNStreamDecoder {
    enum Result {
        case ok
        case end
        case error
    }

    private static let bufferSize = 0x40000
    private static let slideThreshold = 0x20000
    private static let history = 0x10000
    private static let allocationSize = 2 * bufferSize + 8

    /// The input buffer at offset 0, the output buffer at `bufferSize`.
    private let base: UnsafeMutablePointer<UInt8>
    private var decoder = LZVNOpcodeDecoder()
    private var emitted = LZVNStreamDecoder.bufferSize
    private var finalizeSeen = false
    private var inputDone = false
    private var endOfStream = false
    private var done = false
    /// The furthest input byte ever stored.
    private var inputHighWater = 0

    init() {
        // Zero-filled memory, recycled between streams (only the bytes a stream touched are cleared).
        base = ZeroedBufferPool.shared.take(size: Self.allocationSize)!.assumingMemoryBound(to: UInt8.self)
        decoder.dst = Self.bufferSize
        decoder.dstBegin = Self.bufferSize
        decoder.dstEnd = 2 * Self.bufferSize
    }

    deinit {
        // Writes stay below the input high-water mark and, in the output region, below the furthest
        // byte the opcode decoder wrote (which covers its word-wide overshoot).
        let outputEnd = Swift.max(decoder.written, decoder.dst) + 16
        ZeroedBufferPool.shared.give(
            UnsafeMutableRawPointer(base), size: Self.allocationSize,
            dirty: [0..<(inputHighWater + 16), Self.bufferSize..<outputEnd])
    }

    func process(
        availableIn: inout Int, nextIn: inout UnsafePointer<UInt8>, availableOut: inout Int,
        nextOut: inout UnsafeMutablePointer<UInt8>, finalize: Bool
    ) -> Result {
        if finalize { finalizeSeen = true }
        var noError = true
        let outputStart = Self.bufferSize
        while true {
            var taken = 0
            if !inputDone {
                taken = min(availableIn, Self.bufferSize - decoder.srcEnd)
                if taken >= 1 {
                    (base + decoder.srcEnd).update(from: nextIn, count: taken)
                    decoder.srcEnd += taken
                    inputHighWater = max(inputHighWater, decoder.srcEnd)
                    nextIn += taken
                    availableIn -= taken
                }
                if availableIn == 0 && finalizeSeen { inputDone = true }
            }
            if emitted >= outputStart + Self.slideThreshold {
                let keepFrom = min(emitted, decoder.dst - Self.history)
                if keepFrom > decoder.dstBegin {
                    let count = decoder.dst - keepFrom
                    if count != 0 { (base + decoder.dstBegin).update(from: base + keepFrom, count: count) }
                    emitted -= keepFrom - decoder.dstBegin
                    decoder.dst -= keepFrom - decoder.dstBegin
                }
            }
            var decoded: LZVNOpcodeDecoder.Result?
            if !endOfStream && decoder.dst < decoder.dstEnd {
                let result = decoder.decode(base)
                if result == .invalid { noError = false }
                if decoder.endOfStream { endOfStream = true }
                decoded = result
            }
            if done { return noError ? .end : .error }
            let copied = min(availableOut, decoder.dst - emitted)
            if copied >= 1 {
                nextOut.update(from: base + emitted, count: copied)
                emitted += copied
                nextOut += copied
                availableOut -= copied
            }
            if endOfStream && emitted == decoder.dst {
                done = true
                return noError ? .end : .error
            }
            if decoder.src >= Self.slideThreshold {
                let count = decoder.srcEnd - decoder.src
                if count >= 1 { base.update(from: base + decoder.src, count: count) }
                decoder.src = 0
                decoder.srcEnd = count
            }
            if copied != 0 || taken != 0 { continue }
            if decoded == .sourceTruncated && inputDone { return .error }
            return noError ? .ok : .error
        }
    }
}
