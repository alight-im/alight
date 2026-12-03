import Foundation

/// An encoder-decoder that writes its processed output to a closure.
///
/// The filter drives one `compression_stream`. Every `compression_stream_process` call is given the
/// filter's whole buffer as destination, and whatever the call produced is handed to the closure
/// before the call's status is examined, so output arrives in pieces of at most `bufferCapacity`
/// bytes while input is still being written.
public final class OutputFilter {
    private var stream: FilterStream
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferCapacity: Int
    private let writeOutput: (Data?) throws -> Void
    private var finalized = false

    /// Creates a filter.
    ///
    /// - Parameters:
    ///   - operation: Whether written data is compressed or decompressed.
    ///   - algorithm: The stream algorithm. One the stream API refuses throws `FilterError.invalidState`.
    ///   - bufferCapacity: The size of the output buffer, and so the largest piece handed to
    ///     `writingTo`. A capacity of zero is accepted here; the stream then cannot produce output
    ///     and the first processing call throws `FilterError.invalidData`.
    ///   - writingTo: Receives each piece of output, then `nil` once when the stream has ended.
    public init(
        _ operation: FilterOperation, using algorithm: Algorithm, bufferCapacity: Int = 65_536,
        writingTo: @escaping (Data?) throws -> Void
    ) throws {
        stream = try FilterStream(operation, using: algorithm)
        buffer = .allocate(capacity: bufferCapacity)
        self.bufferCapacity = bufferCapacity
        writeOutput = writingTo
    }

    /// Feeds `data` to the stream, handing output to the closure as it is produced.
    ///
    /// `nil` or empty data finalizes the filter instead. Data written to a finalized filter throws
    /// `FilterError.invalidData`.
    ///
    /// Each region of the data is offered to the stream until the stream has taken all of it. A
    /// decoder whose stream has ended either keeps taking input and ignores it (LZFSE, ZLIB) or
    /// takes none (LZ4, LZMA, Brotli); see
    /// `CompressionCompatibility.outputFilterWriteNeverReturnsPastStreamEnd27` for the second kind.
    public func write<D: DataProtocol>(_ data: D?) throws {
        guard let data, !data.isEmpty else {
            try finalize()
            return
        }
        guard !finalized else { throw FilterError.invalidData }
        let stopsAtStreamEnd = !CompressionCompatibility.outputFilterWriteNeverReturnsPastStreamEnd27
        for region in data.regions {
            try region.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress else { return }
                stream.stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
                stream.stream.src_size = bytes.count
                // The source pointer dies with this closure: whatever happens, the stream is left
                // with no input rather than a dangling one.
                defer { stream.stream.src_size = 0 }
                while stream.stream.src_size > 0 {
                    let status = try process(finalizing: false)
                    if stopsAtStreamEnd, status == COMPRESSION_STATUS_END { return }
                }
            }
        }
    }

    /// Ends the stream: processes with no input until the stream reports its end, then calls the
    /// closure with `nil`.
    ///
    /// Finalizing again after that does nothing. A finalize that threw (from the stream or from the
    /// closure) leaves the filter unfinished, and a later call resumes where the stream stands.
    public func finalize() throws {
        guard !finalized else { return }
        stream.stream.src_size = 0
        var status = COMPRESSION_STATUS_OK
        while status != COMPRESSION_STATUS_END {
            status = try process(finalizing: true)
        }
        finalized = true
        try writeOutput(nil)
    }

    /// One stream call into the whole buffer. Output is delivered before a stream error is thrown,
    /// so a damaged stream still yields what decoded ahead of the damage.
    private func process(finalizing: Bool) throws -> compression_status {
        stream.stream.dst_ptr = buffer
        stream.stream.dst_size = bufferCapacity
        let outcome: Result<compression_status, FilterError>
        do {
            outcome = .success(try stream.process(finalizing: finalizing))
        } catch {
            outcome = .failure(error)
        }
        let produced = bufferCapacity - stream.stream.dst_size
        if produced > 0 {
            try writeOutput(Data(bytes: buffer, count: produced))
        }
        return try outcome.get()
    }

    deinit {
        // A filter dropped before it was finalized is finalized here, so its closure still receives
        // the rest of the output. Nothing can receive an error from a deinitializer; a failed
        // finalize here ends the stream where it stands, as on the platform.
        do {
            try finalize()
        } catch {
            finalized = true
        }
        buffer.deallocate()
    }
}
