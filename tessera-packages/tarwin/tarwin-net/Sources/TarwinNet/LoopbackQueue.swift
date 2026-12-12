import TarwinNetIPv6
/// Frames published onto a driverless loopback interface and still waiting
/// to re-enter the wire input chain.
///
/// Allocation-free (decisions NET-036, NET-133). The queue is fixed owner
/// memory: one `MessageRing` whose origins are deliberately zero because a
/// looped frame has no peer origin or receive timestamp of its own. A frame
/// costs one packet slot plus its length in the byte ring. Full memory is
/// backpressure to the publisher, never silent loss or growth. Copies of
/// this value name the same storage.
public struct LoopbackFrame {
  /// The frame in one piece, or in two pieces when it crosses the end of
  /// the byte ring. The views are of the queue's storage and stand until
  /// that frame is removed.
  public let first: PacketBytes
  public let second: PacketBytes

  public var length: Int { first.count + second.count }
  public var isEmpty: Bool { length == 0 }

  /// Copy the whole frame into `writer`. False, writing nothing, when the
  /// destination is smaller than the frame.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard length <= writer.remaining else { return false }
    return writer.append(first) && writer.append(second)
  }
}

/// Fixed-memory FIFO of loopback frames, oldest first. Removal is explicit
/// and normally happens only after input has consumed the oldest frame:
/// memory for that frame therefore cannot be reused while the input parser
/// still reads it, even when the input path publishes an answering frame.
public struct LoopbackQueue {
  private let ring: MessageRing

  /// The most frames and payload bytes one queue can be formatted for.
  public static var packetLimit: Int { MessageRing.packetLimit }
  public static var byteLimit: Int { MessageRing.byteLimit }

  /// Words of storage for `packets` frames; nil outside `1...packetLimit`.
  public static func storageWords(packets: Int) -> Int? {
    MessageRing.storageWords(packets: packets)
  }

  /// Format the storage as an empty queue of `packets` frames and
  /// `bytes.count` payload bytes. Nil when the storage cannot hold that
  /// ring.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    packets: Int
  ) {
    guard let ring = MessageRing(formatting: words, bytes: bytes, packets: packets)
    else { return nil }
    self.ring = ring
  }

  /// Use storage a queue was formatted in. Nil when it is not a message
  /// ring that fits the storage.
  public init?(
    attaching words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard let ring = MessageRing(attaching: words, bytes: bytes) else { return nil }
    self.ring = ring
  }

  public var count: Int { ring.count }
  public var packets: Int { ring.packets }
  public var bytesQueued: Int { ring.bytesQueued }
  public var byteCapacity: Int { ring.byteCapacity }
  public var isEmpty: Bool { count == 0 }

  /// Hold `frame` as the newest loopback frame. False, changing nothing,
  /// when every packet slot is taken or the frame does not fit the bytes
  /// left.
  public func append(_ frame: PacketBytes) -> Bool {
    ring.append(
      frame,
      origin: MessageOrigin(source: NetAddress(v4: 0), sourcePort: 0, receivedAt: 0))
  }

  /// The oldest frame, or nil when the queue is empty.
  public func first() -> LoopbackFrame? {
    guard count > 0 else { return nil }
    let held = ring.message(at: 0)
    return LoopbackFrame(first: held.first, second: held.second)
  }

  /// Drop the oldest frame.
  public func removeFirst() {
    ring.removeFirst()
  }

  /// Drop every frame.
  public func removeAll() {
    ring.removeAll()
  }

  /// Move every frame into `other`, which must be empty and have room for
  /// them. False, changing nothing, otherwise. This queue is empty
  /// afterwards.
  public func move(into other: LoopbackQueue) -> Bool {
    ring.move(into: other.ring)
  }
}
