import TarwinObject

/// A kernel-private Service object bound to one server end of one channel.
/// The object is the scheduler-visible service identity; the channel endpoint
/// remains the transport whose closure decides PeerClosed. Construction is
/// the binding witness: kernel assembly must retain exactly one witness for
/// the service object's lifetime and never publish the private object as a
/// user handle type.
public struct ServiceEnd {
  public let object: UnsafePointer<ObjectHeader>
  public let end: ChannelEnd
  public let endpoint: UInt64

  public init?(object: UnsafePointer<ObjectHeader>, pair: borrowing ChannelPair, end: ChannelEnd) {
    guard object.pointee.kind == TarwinKind.service else { return nil }
    self.object = object
    self.end = end
    self.endpoint = pair.endpointKoid(end)
  }

  public var service: UInt64 { object.pointee.koid }

  /// The endpoint koid is boot-unique, so matching it also proves this is the
  /// same pair and end captured when the binding witness was constructed.
  public func bound(to pair: borrowing ChannelPair) -> Bool {
    pair.endpointKoid(end) == endpoint
  }
}
