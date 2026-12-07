/// A blob pack that arrived whole but would not unpack: the decoder refused
/// the stream. Fewer blobs at once, down to one blob asked for unpacked,
/// still get every blob, and the one that fails alone names the blob the
/// server packs wrongly.
public struct BlobPackUndecodable: Error, CustomStringConvertible {
  /// Why the decoder refused the stream.
  public let reason: String
  /// How many bytes the pack had.
  public let bytes: Int

  public init(reason: String, bytes: Int) {
    self.reason = reason
    self.bytes = bytes
  }

  public var description: String {
    "the blob pack (\(bytes) bytes) does not unpack: \(reason)"
  }
}
