// §24.4 confidential-migration output buffering. Network sockets and host
// byte streams commonly accept a prefix of one write; migration emission has
// the opposite contract: false means no byte of the frame was accepted. This
// queue is the small adapter between those shapes. A complete TVMS frame is
// either copied whole into bounded monitor memory before emission is accepted
// or refused before any byte of it exists in the queue. The queue is then
// drained through consumers that may write arbitrary prefixes.
//
// The queue is connection-local ciphertext buffering only. It is not a
// migration retransmission store: when a connection is replaced, every byte
// still here is dropped with that connection and the migration positions in
// the endpoint decide what is emitted again under fresh keys.

/// The outcome of one drain attempt. A consumer can make progress and still
/// leave bytes queued; neither bit of evidence is collapsed into the other.
public struct MigrationConfidentialOutputDrain: Equatable, Sendable {
  /// Bytes the consumer accepted during this call.
  public let bytesWritten: Int
  /// Whether no accepted ciphertext remains queued.
  public let queueIsEmpty: Bool
  /// Whether the consumer reported failure. A failure after earlier progress
  /// keeps the unaccepted suffix queued, but the network connection itself is
  /// normally ambiguous and must be replaced rather than retried.
  public let failed: Bool
}

/// A bounded first-in-first-out buffer of complete confidential-transport
/// frames. Capacity is deliberately fixed at construction: memory use does
/// not grow with guest memory size, migration history or peer behaviour.
/// Frames larger than the remaining capacity are refused atomically. A frame
/// larger than total capacity is therefore permanently unsendable through
/// this queue, so production composition chooses a capacity at least one
/// maximum-size TVMS frame plus the control and data pipelining it intends.
public struct MigrationConfidentialOutputQueue: Sendable {
  public let capacity: Int
  private var bytes: [UInt8] = []
  private var start = 0

  public init?(capacity: Int) {
    guard capacity > 0 else { return nil }
    self.capacity = capacity
  }

  /// Ciphertext bytes accepted but not yet consumed. This is connection
  /// output pressure, not migration-state retransmission evidence.
  public var queuedBytes: Int { bytes.count - start }
  public var isEmpty: Bool { queuedBytes == 0 }

  /// Whether one frame of `count` bytes can currently be accepted whole.
  public func canAccept(frameBytes count: Int) -> Bool {
    count > 0 && count <= capacity - queuedBytes
  }

  private mutating func compact() {
    if start == bytes.count {
      bytes.removeAll(keepingCapacity: true)
      start = 0
    } else if start >= 65_536 {
      bytes.removeFirst(start)
      start = 0
    }
  }

  /// Accept one complete encrypted frame or none of it. False is definite
  /// pre-effect backpressure and is safe to return directly to migration
  /// emission: no byte of `frame` is exposed to the network consumer and the
  /// migration transfer's retry can emit the same migration position later.
  public mutating func accept(_ frame: [UInt8]) -> Bool {
    guard canAccept(frameBytes: frame.count) else { return false }
    bytes.append(contentsOf: frame)
    return true
  }

  /// Drain accepted bytes through a consumer that may write a prefix. The
  /// consumer returns the number of leading bytes it accepted, zero when it
  /// would block and nil on failure. Returning more than the supplied slice
  /// is a consumer contract violation and is treated as failure without
  /// inventing progress.
  public mutating func drain(
    send: (ArraySlice<UInt8>) -> Int?
  ) -> MigrationConfidentialOutputDrain {
    var written = 0
    var failed = false
    while start < bytes.count {
      let available = bytes.count - start
      let supplied = bytes[start..<bytes.count]
      guard let count = send(supplied) else {
        failed = true
        break
      }
      guard count >= 0, count <= available else {
        failed = true
        break
      }
      guard count != 0 else { break }
      start += count
      written += count
    }
    compact()
    return MigrationConfidentialOutputDrain(
      bytesWritten: written, queueIsEmpty: queuedBytes == 0, failed: failed)
  }

  /// Drop every undrained ciphertext byte because its confidential connection
  /// is ending. This must not be used as a way to discard output while the
  /// same connection continues: consumed transport sequence numbers would no
  /// longer match the bytes the peer can receive. It is exactly the reset
  /// edge of `MigrationConfidentialPeer.replacementConnection`.
  public mutating func dropForReplacementConnection() {
    bytes.removeAll(keepingCapacity: false)
    start = 0
  }
}
