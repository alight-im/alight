/// The `compression_stream` a filter drives, created for one operation and algorithm and destroyed
/// with the filter that owns it.
struct FilterStream: ~Copyable {
    var stream: compression_stream

    /// Starts a stream, or throws `FilterError.invalidState` when the stream API refuses the
    /// operation or algorithm (LZBITMAP has no stream coder).
    init(_ operation: FilterOperation, using algorithm: Algorithm) throws(FilterError) {
        // The stream API never reads the buffer pointers of an empty buffer; these are placeholders
        // until the filter points the stream at real memory.
        guard let emptySource = UnsafePointer<UInt8>(bitPattern: 1),
            let emptyDestination = UnsafeMutablePointer<UInt8>(bitPattern: 1)
        else { throw FilterError.invalidState }
        var stream = compression_stream(
            dst_ptr: emptyDestination, dst_size: 0, src_ptr: emptySource, src_size: 0, state: nil)
        guard compression_stream_init(&stream, operation.rawValue, algorithm.rawValue) == COMPRESSION_STATUS_OK else {
            throw FilterError.invalidState
        }
        self.stream = stream
    }

    /// Runs one `compression_stream_process` call and returns its status, throwing
    /// `FilterError.invalidData` when the stream reports an error.
    mutating func process(finalizing: Bool) throws(FilterError) -> compression_status {
        let flags = finalizing ? Int32(bitPattern: COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        let status = compression_stream_process(&stream, flags)
        guard status != COMPRESSION_STATUS_ERROR else { throw FilterError.invalidData }
        return status
    }

    deinit {
        var stream = stream
        // Destroying a stream fails only for one that was never initialized, which `init` rules out.
        _ = compression_stream_destroy(&stream)
    }
}
