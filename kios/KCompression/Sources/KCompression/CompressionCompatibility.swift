/// Switches for platform behavior that is wrong but observable, reproduced so code behaves here as
/// it does on the platform.
///
/// Every switch is on by default. A switch is task-local: turn one off for a piece of work with
/// `CompressionCompatibility.$name.withValue(false) { ... }`.
public enum CompressionCompatibility {
    /// `OutputFilter.write(_:)` keeps offering its data to the stream until the stream has taken all
    /// of it. The LZ4, LZMA and Brotli decoders take nothing once their stream has ended, so a write
    /// of data that reaches past the end of such a stream never returns.
    ///
    /// Turned off, a write returns once the stream has ended and the data past the end is ignored,
    /// which is what the LZFSE and ZLIB decoders do on their own.
    @TaskLocal public static var outputFilterWriteNeverReturnsPastStreamEnd27 = true
}
