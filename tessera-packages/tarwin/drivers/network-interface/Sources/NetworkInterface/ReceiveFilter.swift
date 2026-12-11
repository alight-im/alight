import TarwinDeviceKit

/// Why a receive filter cannot be accepted.
public enum NetworkReceiveFilterRefusal: Error, Equatable, Sendable {
  /// An entry in the group list is an individual address. Group filtering
  /// cannot name one station: the interface's own station already passes and
  /// other individual destinations never do.
  case individualAddress(NetworkHardwareAddress)
}

/// Which frames the device passes up besides those to its own station
/// address and broadcasts.
///
/// Nil multicast evidence means every group address; an empty list means no
/// group address beyond broadcast. This is exact family semantics rather
/// than a hardware capability bitmap. Hardware may implement a perfect
/// prefix, but the driver remains responsible for dropping what the
/// hardware's imperfect filter or promiscuous hardware mode passes through.
public struct NetworkReceiveFilter: Equatable, Sendable {
  public var promiscuous: Bool
  /// Group addresses to receive, in the order hardware programming uses;
  /// nil for every group address. Membership tests use the derived hash
  /// table rather than scanning this list in every received frame.
  public var multicast: [NetworkHardwareAddress]? {
    didSet { multicastSet = multicast.map { Set($0) } }
  }
  private var multicastSet: Set<NetworkHardwareAddress>?

  public init(promiscuous: Bool = false, multicast: [NetworkHardwareAddress]? = nil) {
    self.promiscuous = promiscuous
    self.multicast = multicast
    multicastSet = multicast.map { Set($0) }
  }

  /// Converts wire-shaped group octets. Nil when an entry is not exactly six
  /// bytes; group membership remains validation rather than conversion.
  public init?(promiscuous: Bool = false, multicastBytes: [[UInt8]]?) {
    self.promiscuous = promiscuous
    if let multicastBytes {
      var groups: [NetworkHardwareAddress] = []
      groups.reserveCapacity(multicastBytes.count)
      for bytes in multicastBytes {
        guard let group = NetworkHardwareAddress(bytes: bytes) else { return nil }
        groups.append(group)
      }
      multicast = groups
      multicastSet = Set(groups)
    } else {
      multicast = nil
      multicastSet = nil
    }
  }

  /// The exact reason the filter is invalid, if there is one.
  public var validationRefusal: NetworkReceiveFilterRefusal? {
    guard let multicast else { return nil }
    for group in multicast where !group.isGroup { return .individualAddress(group) }
    return nil
  }

  /// Validates the filter as a family endpoint request. The same request
  /// error wording is intentionally kept at driver boundaries; the typed
  /// refusal above is for composable evidence.
  public func validate() -> Result<Void, DriverError> {
    validationRefusal == nil ? .success(()) : .failure(.invalidRequest("not a group address"))
  }

  /// Whether a frame for `destination` passes this exact filter on an
  /// interface whose station is `station`.
  ///
  /// The order matters and is deliberately simple: promiscuous mode passes
  /// everything; unicast to the interface and broadcast always pass; other
  /// individual destinations never pass; nil group evidence passes every
  /// remaining group address; otherwise membership is exact. An invalid
  /// filter fails closed rather than broadening admission.
  public func accepts(destination: NetworkHardwareAddress, station: NetworkHardwareAddress) -> Bool {
    guard validationRefusal == nil else { return false }
    if promiscuous { return true }
    if destination == station || destination.isBroadcast { return true }
    guard destination.isGroup else { return false }
    guard multicast != nil else { return true }
    return multicastSet?.contains(destination) == true
  }

  /// Whether the Ethernet frame beginning with `bytes` passes the filter.
  /// Fewer than six bytes cannot even name a destination and never pass.
  public func accepts(frame bytes: [UInt8], station: NetworkHardwareAddress) -> Bool {
    accepts(frameCount: bytes.count, byteAt: { bytes[$0] }, station: station)
  }

  /// Logical-byte form for a frame split across ring records or buffers.
  /// Only the six destination bytes are read; a gap or short frame cannot
  /// name a destination and therefore fails closed.
  public func accepts(
    frameCount: Int, byteAt: (Int) -> UInt8?, station: NetworkHardwareAddress
  ) -> Bool {
    guard frameCount >= NetworkHardwareAddress.byteCount else { return false }
    guard let octet0 = byteAt(0), let octet1 = byteAt(1), let octet2 = byteAt(2),
      let octet3 = byteAt(3), let octet4 = byteAt(4), let octet5 = byteAt(5)
    else { return false }
    let destination = NetworkHardwareAddress(octet0, octet1, octet2, octet3, octet4, octet5)
    return accepts(destination: destination, station: station)
  }
}
