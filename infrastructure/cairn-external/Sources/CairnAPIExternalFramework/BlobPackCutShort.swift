/// A blob pack that stopped before its end-of-stream block. The server
/// streams a pack in pieces after answering 200 and can only report a later
/// piece failing (its memory budget busy, a blob unreadable) by stopping;
/// asking for fewer blobs at once gets past it, since a pack of one piece
/// reports a busy budget as a status instead.
public struct BlobPackCutShort: Error, CustomStringConvertible {
  /// How many bytes of the pack arrived before it stopped.
  public let receivedBytes: Int

  public init(receivedBytes: Int) {
    self.receivedBytes = receivedBytes
  }

  public var description: String {
    "the server stopped the blob pack short of its end, after \(receivedBytes) bytes"
  }
}
