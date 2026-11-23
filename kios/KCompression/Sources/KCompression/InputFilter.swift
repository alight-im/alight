import Foundation

/// An encoder-decoder that pulls its input from a closure.
///
/// The filter drives one `compression_stream`, decoding or encoding straight into the data it
/// returns. It asks the closure for more input only when the stream has consumed everything it was
/// given, so input is read no further ahead than the stream needs to fill a request.
public final class InputFilter<D: DataProtocol> {
    private var stream: FilterStream
    private let bufferCapacity: Int
    private let read: (Int) throws -> D?
    /// The input the stream is working through; its last `stream.src_size` bytes are unconsumed.
    private var input: Data?
    /// Whether the closure has reported the end of the input (`nil` or empty data).
    private var inputEnded = false
    /// Whether the stream has reported its end.
    private var streamEnded = false
    /// Whether the stream has reported an error. A failed stream stays failed: every later read
    /// throws without asking the closure for more input.
    private var streamFailed = false

    /// Creates a filter.
    ///
    /// - Parameters:
    ///   - operation: Whether the input is compressed or decompressed.
    ///   - algorithm: The stream algorithm. One the stream API refuses throws `FilterError.invalidState`.
    ///   - bufferCapacity: The length passed to `readingFrom` on every call.
    ///   - readingFrom: Returns the next piece of input. `nil` or empty data ends the input; the
    ///     closure is not called again after that.
    public init(
        _ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65_536,
        readingFrom: @escaping (Int) throws -> D?
    ) throws {
        stream = try FilterStream(operation, using: algorithm)
        self.bufferCapacity = bufferCapacity
        read = readingFrom
    }

    /// Returns up to `count` bytes of processed data, or `nil` once the stream has ended.
    ///
    /// The result is shorter than `count` only when the stream ends inside it. An error thrown by
    /// the closure passes through and leaves the filter where it was, so the call can be repeated;
    /// a stream error throws `FilterError.invalidData`.
    ///
    /// - Precondition: `count` is greater than zero.
    public func readData(ofLength count: Int) throws -> Data? {
        precondition(count > 0, "number of bytes to read can't be 0")
        guard !streamFailed else { throw FilterError.invalidData }
        guard !streamEnded else { return nil }
        var result = Data(count: count)
        // Whatever happens, the destination dies with this call.
        defer { stream.stream.dst_size = 0 }
        try result.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            guard let base = destination.baseAddress else { return }
            stream.stream.dst_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.stream.dst_size = count
            while stream.stream.dst_size > 0, !streamEnded {
                if stream.stream.src_size == 0, !inputEnded {
                    try refill()
                }
                try process()
            }
        }
        result.count = count - stream.stream.dst_size
        return result
    }

    /// Asks the closure for the next piece of input.
    private func refill() throws {
        let part = try read(bufferCapacity)
        input = part.map { $0 as? Data ?? Data($0) }
        stream.stream.src_size = input?.count ?? 0
        if stream.stream.src_size == 0 { inputEnded = true }
    }

    /// One stream call over the unconsumed input, finalizing once the input has ended.
    private func process() throws {
        let unconsumed = stream.stream.src_size
        let status: compression_status
        do {
            if let input, unconsumed > 0 {
                status = try input.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) throws(FilterError) -> compression_status in
                    guard let base = bytes.baseAddress else { throw FilterError.invalidState }
                    stream.stream.src_ptr = (base + (bytes.count - unconsumed)).assumingMemoryBound(to: UInt8.self)
                    return try stream.process(finalizing: inputEnded)
                }
            } else {
                status = try stream.process(finalizing: inputEnded)
            }
        } catch {
            streamFailed = true
            throw error
        }
        if status == COMPRESSION_STATUS_END { streamEnded = true }
    }
}
