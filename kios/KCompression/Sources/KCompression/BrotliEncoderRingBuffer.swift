/// The encoder's input window (brotli 1.0.9 `ringbuffer.h`): `size` bytes addressed by `mask`,
/// followed by a copy of the first `tailSize` bytes so matches can run past the wrap point, with
/// two bytes before and seven zero bytes after for unaligned hashing loads.
final class BrotliEncoderRingBuffer {
    private static let slackForEightByteHashing = 7

    let size: Int
    let mask: Int
    let tailSize: Int
    let totalSize: Int
    private(set) var currentSize = 0
    /// The write position; bit 31 marks that the buffer has wrapped at least once.
    private(set) var position: UInt32 = 0
    private var storage: UnsafeMutablePointer<UInt8>?

    init(windowBits: Int, tailBits: Int) {
        size = 1 << windowBits
        mask = size - 1
        tailSize = 1 << tailBits
        totalSize = size + tailSize
        initBuffer(0)
    }

    deinit { storage?.deallocate() }

    /// The first data byte; `buffer[-2]` and `buffer[-1]` mirror the last two bytes of the window.
    var buffer: UnsafeMutablePointer<UInt8> { storage! + 2 }

    private func initBuffer(_ length: Int) {
        let newStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 2 + length + Self.slackForEightByteHashing)
        newStorage.initialize(repeating: 0, count: 2 + length + Self.slackForEightByteHashing)
        if let storage {
            newStorage.update(from: storage, count: 2 + currentSize + Self.slackForEightByteHashing)
            storage.deallocate()
        }
        storage = newStorage
        currentSize = length
        let buffer = newStorage + 2
        buffer[-2] = 0
        buffer[-1] = 0
        for i in 0..<Self.slackForEightByteHashing { buffer[currentSize + i] = 0 }
    }

    private func writeTail(_ bytes: UnsafePointer<UInt8>, count n: Int) {
        let maskedPosition = Int(position) & mask
        if maskedPosition < tailSize {
            let p = size + maskedPosition
            (buffer + p).update(from: bytes, count: min(n, tailSize - maskedPosition))
        }
    }

    /// Appends `n` input bytes (`RingBufferWrite`).
    func write(_ bytes: UnsafePointer<UInt8>, count n: Int) {
        if position == 0 && n < tailSize {
            position = UInt32(n)
            initBuffer(n)
            buffer.update(from: bytes, count: n)
            return
        }
        if currentSize < totalSize {
            initBuffer(totalSize)
            buffer[size - 2] = 0
            buffer[size - 1] = 0
            buffer[size] = 241
        }
        let maskedPosition = Int(position) & mask
        writeTail(bytes, count: n)
        if maskedPosition + n <= size {
            (buffer + maskedPosition).update(from: bytes, count: n)
        } else {
            (buffer + maskedPosition).update(from: bytes, count: min(n, totalSize - maskedPosition))
            buffer.update(from: bytes + (size - maskedPosition), count: n - (size - maskedPosition))
        }
        let notFirstLap = position & (1 << 31) != 0
        let positionMask: UInt32 = (1 << 31) - 1
        buffer[-2] = buffer[size - 2]
        buffer[-1] = buffer[size - 1]
        position = (position & positionMask) &+ (UInt32(truncatingIfNeeded: n) & positionMask)
        if notFirstLap { position |= 1 << 31 }
    }

    /// Clears the seven bytes after the data while the first lap is written (`CopyInputToRingBuffer`).
    func clearSlackAfterData() {
        if Int(position) <= mask {
            (buffer + Int(position)).update(repeating: 0, count: Self.slackForEightByteHashing)
        }
    }
}
