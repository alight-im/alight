import Foundation

#if canImport(Compression)
  import Compression
#endif

/// LZFSE packing for Cairn's wire formats, streamed so unpacking never
/// holds more than its limit.
public enum Lzfse {
  /// Output is produced this many bytes at a time.
  static let chunkSize = 1 << 20

  /// `data` packed as one LZFSE stream.
  public static func compress(_ data: Data) throws(PackCompressionError) -> Data {
    #if canImport(Compression)
      try run(COMPRESSION_STREAM_ENCODE, data, limit: Int.max)
    #else
      try PortableLzfse.compress(data)
    #endif
  }

  /// The LZFSE stream `data`, unpacked; throws ``PackCompressionError/overLimit(_:)``
  /// as soon as the output would pass `limit` bytes, so an archive that
  /// unpacks to gigabytes is refused before it is decoded.
  public static func decompress(_ data: Data, upTo limit: Int) throws(PackCompressionError) -> Data {
    let found = PackEncoding.of(data)
    guard found == .lzfse else { throw .notLzfse(found: found) }
    #if canImport(Compression)
      let output = try run(COMPRESSION_STREAM_DECODE, data, limit: limit)
      // Apple's decoder consumes and ignores whatever follows the stream, so
      // the end-of-stream block must be the input's last four bytes.
      guard data.suffix(4).elementsEqual(endOfStream) else { throw .trailingData }
      return output
    #else
      return try PortableLzfse.decompress(data, upTo: limit)
    #endif
  }

  /// The block that ends every LZFSE stream: `bvx$`.
  static let endOfStream: [UInt8] = [0x62, 0x76, 0x78, 0x24]

  /// The block that ends every LZFSE stream (`bvx$`): what a writer that
  /// joins several streams' blocks into one drops from each and appends once.
  public static var endOfStreamBlock: [UInt8] { endOfStream }

  #if canImport(Compression)
  private static func run(
    _ operation: compression_stream_operation, _ input: Data, limit: Int
  ) throws(PackCompressionError) -> Data {
    let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    defer { stream.deallocate() }
    guard compression_stream_init(stream, operation, COMPRESSION_LZFSE) == COMPRESSION_STATUS_OK else {
      throw .unavailable
    }
    defer { _ = compression_stream_destroy(stream) }
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
    defer { buffer.deallocate() }
    let finalize = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
    var output = Data()
    let failure: PackCompressionError? = input.withUnsafeBytes { raw in
      // An empty input still needs a valid pointer; nothing is read from it.
      stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(buffer)
      stream.pointee.src_size = raw.count
      while true {
        stream.pointee.dst_ptr = buffer
        stream.pointee.dst_size = chunkSize
        let status = compression_stream_process(stream, finalize)
        let produced = chunkSize - stream.pointee.dst_size
        if produced > limit - output.count { return .overLimit(limit) }
        output.append(buffer, count: produced)
        switch status {
        case COMPRESSION_STATUS_END:
          return operation == COMPRESSION_STREAM_DECODE && stream.pointee.src_size > 0
            ? .trailingData : nil
        case COMPRESSION_STATUS_OK:
          // Finalizing with input left must keep producing; no progress at
          // all means the stream ran out before its end marker.
          if produced == 0 && stream.pointee.src_size == 0 { return .cutShort }
        default:
          return .damaged
        }
      }
    }
    if let failure { throw failure }
    return output
  }
  #endif
}
