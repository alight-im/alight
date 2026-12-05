/// Why LZFSE packing or unpacking failed.
public enum PackCompressionError: Error, Sendable, Equatable, CustomStringConvertible {
  /// The Compression framework could not start a stream.
  case unavailable
  /// The bytes are not LZFSE; `found` names what they are instead.
  case notLzfse(found: PackEncoding?)
  /// The stream ended before its end marker.
  case cutShort
  /// Unpacking would exceed the caller's limit.
  case overLimit(Int)
  /// The decoder rejected the stream.
  case damaged
  /// Bytes follow the stream's end marker.
  case trailingData

  public var description: String {
    switch self {
    case .unavailable:
      "the Compression framework could not start an LZFSE stream"
    case .notLzfse(found: .zstd):
      "the data is zstd, not LZFSE: it was written by an older Cairn"
    case .notLzfse:
      "the data is not an LZFSE stream"
    case .cutShort:
      "the LZFSE stream is cut short"
    case .overLimit(let limit):
      "the unpacked data exceeds \(limit) bytes"
    case .damaged:
      "the LZFSE stream is damaged"
    case .trailingData:
      "bytes follow the end of the LZFSE stream"
    }
  }
}
