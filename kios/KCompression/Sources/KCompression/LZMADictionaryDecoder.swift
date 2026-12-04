import Foundation

/// The outcome of one step of a liblzma decoder.
///
/// liblzma distinguishes many error codes, but libcompression maps every one of them to
/// `COMPRESSION_STATUS_ERROR`, and nothing in the decoder chain branches on which error it saw.
enum LZMACoderStatus {
    case ok
    case streamEnd
    case error
}

/// One link of liblzma's decoder chain (`lzma_next_coder.code`), always driven with `LZMA_RUN`
/// the way libcompression drives it.
protocol LZMAChainDecoder: AnyObject {
    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus
}

/// A decoder that writes into an LZ dictionary (`lzma_lz_decoder.code`): LZMA1 or LZMA2.
protocol LZMADictionaryCoder: AnyObject {
    func decode(
        _ dictionary: inout LZMADictionary, _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int
    ) -> LZMACoderStatus
}

/// liblzma's circular history buffer (`lzma_dict`).
struct LZMADictionary {
    let buffer: UnsafeMutablePointer<UInt8>
    let size: Int
    /// Where the next byte is written; wraps to 0 once it reaches `size`.
    var position = 0
    /// How many bytes of history are valid.
    var full = 0
    /// The write position decoding must stop at in this call.
    var limit = 0
    /// Set by LZMA2 to have `LZMADictionaryDecoder` reset the history.
    var needsReset = false

    /// The byte `distance + 1` bytes behind the write position (`dict_get`).
    func byte(atDistance distance: Int) -> UInt8 {
        buffer[position - distance - 1 + (distance < position ? 0 : size)]
    }

    /// Writes one byte unless the limit is reached (`dict_put`); returns whether it was blocked.
    mutating func put(_ byte: UInt8) -> Bool {
        guard position < limit else { return true }
        buffer[position] = byte
        position += 1
        full = Swift.max(full, position)
        return false
    }

    /// Copies up to `length` bytes from `distance + 1` bytes back, as far as the limit allows
    /// (`dict_repeat`); returns whether part of the match is left.
    mutating func repeatMatch(distance: Int, length: inout Int) -> Bool {
        let count = Swift.min(limit - position, length)
        length -= count
        var source = position - distance - 1
        if source < 0 { source += size }
        if distance >= count, source + count <= position || source >= position + count, source + count <= size {
            buffer.advanced(by: position).update(from: buffer.advanced(by: source), count: count)
            position += count
        } else {
            for _ in 0..<count {
                buffer[position] = buffer[source]
                position += 1
                source += 1
                if source == size { source = 0 }
            }
        }
        full = Swift.max(full, position)
        return length != 0
    }

    /// Copies stored bytes in, bounded by the limit and by `left` (`dict_write`).
    mutating func write(_ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int, left: inout Int) {
        let count = Swift.min(inSize - inPosition, left, limit - position)
        buffer.advanced(by: position).update(from: input.advanced(by: inPosition), count: count)
        inPosition += count
        position += count
        left -= count
        full = Swift.max(full, position)
    }
}

/// The LZ decoder layer, behaving as liblzma's: the dictionary is decoded into, then copied out.
final class LZMADictionaryDecoder: LZMAChainDecoder {
    /// The largest dictionary allocation that may succeed, or `nil` for no limit beyond the system's.
    /// Tests bind it to stand in for an allocator that refuses a large request.
    @TaskLocal static var allocationLimit: Int?

    private var dictionary: LZMADictionary
    private let coder: LZMADictionaryCoder

    /// `dictionarySize` is rounded the way `lzma_lz_decoder_init` does: at least 4096, then up to a
    /// multiple of 16. The dictionary comes from `malloc`, as liblzma's does, so a large one (up to
    /// 4 GiB from an LZMA2 property of 40 or an all-ones .lzma header) is only reserved: its pages
    /// are committed as decoding reaches them. Returns `nil` when the allocation fails, which
    /// liblzma reports as `LZMA_MEM_ERROR`.
    init?(dictionarySize: UInt64, coder: LZMADictionaryCoder) {
        let size = Int((Swift.max(dictionarySize, 4096) + 15) & ~15)
        if let limit = Self.allocationLimit, size > limit { return nil }
        guard let memory = malloc(size) else { return nil }
        dictionary = LZMADictionary(buffer: memory.bindMemory(to: UInt8.self, capacity: size), size: size)
        self.coder = coder
        reset()
    }

    deinit {
        free(dictionary.buffer)
    }

    private func reset() {
        dictionary.position = 0
        dictionary.full = 0
        dictionary.buffer[dictionary.size - 1] = 0
        dictionary.needsReset = false
    }

    func decode(
        _ input: UnsafePointer<UInt8>, _ inPosition: inout Int, _ inSize: Int,
        _ output: UnsafeMutablePointer<UInt8>, _ outPosition: inout Int, _ outSize: Int
    ) -> LZMACoderStatus {
        while true {
            if dictionary.position == dictionary.size { dictionary.position = 0 }
            let start = dictionary.position
            dictionary.limit = start + Swift.min(outSize - outPosition, dictionary.size - start)
            let status = coder.decode(&dictionary, input, &inPosition, inSize)
            let count = dictionary.position - start
            if count > 0 {
                output.advanced(by: outPosition).update(from: dictionary.buffer.advanced(by: start), count: count)
                outPosition += count
            }
            if dictionary.needsReset {
                reset()
                if status != .ok || outPosition == outSize { return status }
            } else if status != .ok || outPosition == outSize || dictionary.position < dictionary.size {
                return status
            }
        }
    }
}
