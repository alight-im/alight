import TarwinObject

/// A borrowed witness of the kernel-private Service object bound to one
/// server end of one channel. The object is the scheduler-visible service
/// identity; the channel endpoint remains the transport whose closure decides
/// PeerClosed. ServiceBindingTable (or an equivalent fixed kernel registry)
/// owns the object's sole reference and lifetime. Witnesses are valid only
/// while that binding is alive under the owner's channel/service lock, and
/// the private object is never published as a user handle type.
@safe
public struct ServiceEnd {
  public let object: UnsafePointer<ObjectHeader>
  public let end: ChannelEnd
  public let endpoint: UInt64

  public init?(object: UnsafePointer<ObjectHeader>, pair: borrowing ChannelPair, end: ChannelEnd) {
    guard unsafe object.pointee.kind == TarwinKind.service else { return nil }
    unsafe self.object = unsafe object
    self.end = end
    self.endpoint = pair.endpointKoid(end)
  }

  public var service: UInt64 { unsafe object.pointee.koid }

  /// The endpoint koid is boot-unique, so matching it also proves this is the
  /// same pair and end captured when the binding witness was constructed.
  public func bound(to pair: borrowing ChannelPair) -> Bool {
    pair.endpointKoid(end) == endpoint
  }
}
