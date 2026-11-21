public struct RegisteredReceive: Equatable {
  public let process: UInt64
  public let key: UInt64
  public let memory: UInt64
  public let offset: UInt64
  public let length: UInt32

  public init(process: UInt64, key: UInt64, memory: UInt64, offset: UInt64, length: UInt32) {
    self.process = process
    self.key = key
    self.memory = memory
    self.offset = offset
    self.length = length
  }
}
public enum ReceiveResult: Equatable {
  case noMatch
  case policyDenied
  case wouldBlock
  case fault
  case delivered(UInt32)
}

func addressMatches(_ bytes: [UInt8], _ at: Int, _ width: Int, _ bound: [UInt8]) -> Bool {
  if bound.count == 0 { return true }
  if bound.count != width { return false }
  // The family unspecified address is a wildcard socket binding. It is not
  // a wire address: output paths resolve it against interface inventory
  // before encoding, but input demux matches every local destination.
  if bound.allSatisfy({ $0 == 0 }) { return true }
  for i in 0..<width { if bound[i] != bytes[at + i] { return false } }
  return true
}

// Per bound UDP endpoint; peer matching and policy are checked before a
// posted receive can be consumed. The VM pins exactly the registered range;
// teardown owns the unpin. Publish completions under the port credit contract.
public struct UdpEndpoint: Equatable {
  public let process: UInt64
  public let family: IpFamily
  public let port: UInt16
  public let limit: Int
  public var local: [UInt8] = []
  public var peer: [UInt8] = []
  public var peerPort: UInt16 = 0
  public var interfaceId: UInt64 = 0
  /// Multicast groups joined on this endpoint, in join order. Membership
  /// widens delivery: a datagram whose destination is a joined group
  /// matches even when the local binding names a unicast address.
  public internal(set) var groups: [[UInt8]] = []
  /// IP_MULTICAST_TTL / IPV6_MULTICAST_HOPS: hop limit for multicast
  /// egress, overriding whatever the route supplies. Default 1 keeps
  /// multicast on the local link until widened.
  public var multicastTtl: UInt8 = 1
  /// IP_MULTICAST_LOOP / IPV6_MULTICAST_LOOP: whether the interface returns
  /// this endpoint's own multicast transmissions to the receive path.
  /// Enforcement happens at the interface's loopback decision; the endpoint
  /// only records the choice. Default true, the socket-standard default.
  public var multicastLoop = true
  /// IPv6 endpoint surface that also admits IPv4 wire traffic (LibTessera
  /// DualStack). Wire tuples remain IPv4; surface presentation maps them
  /// back to ::ffff/96 at the endpoint boundary.
  public var dualStack = false
  public internal(set) var receives: [RegisteredReceive] = []
  public internal(set) var first: Int = 0
  public internal(set) var count: Int = 0
  public internal(set) var closed: Bool = false

  public mutating func post(
    _ r: RegisteredReceive, _ pinWritable: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    if closed || r.process != process || r.memory == 0 || r.key == 0 || r.length == 0
      || count >= limit || UInt64(r.length - 1) > 0xffff_ffff_ffff_ffff - r.offset
    {
      return false
    }
    for i in 0..<count { if receives[(first + i) % limit].key == r.key { return false } }
    if !pinWritable(process, r.memory, r.offset, r.length) { return false }
    let index = (first + count) % limit
    if index == receives.count { receives.append(r) } else { receives[index] = r }
    count += 1
    return true
  }

  public mutating func deliver(
    _ bytes: [UInt8], _ iface: UInt64, _ permitted: (UInt64, UInt64, [UInt8]) -> Bool,
    _ writePinned: (RegisteredReceive, [UInt8], Int, Int) -> Bool,
    _ done: (RegisteredReceive, UInt32, Bool) -> Void
  ) -> ReceiveResult {
    if closed { return .noMatch }
    switch decodeUdp(bytes) {
    case .accepted(let d):
      guard matches(d, bytes, iface) else { return .noMatch }
      if !permitted(process, iface, bytes) { return .policyDenied }
      if count == 0 { return .wouldBlock }
      let r = receives[first]
      let n = d.length > Int(r.length) ? Int(r.length) : d.length
      let copied = writePinned(r, bytes, d.payload, n)
      count -= 1
      first = (first + 1) % limit
      done(r, copied ? UInt32(n) : 0, copied)
      if !copied { return .fault }
      return .delivered(UInt32(n))
    default: return .noMatch
    }
  }
  private func surfaceMatch(_ bound: [UInt8], wire: [UInt8]) -> Bool {
    if bound.isEmpty || bound.allSatisfy({ $0 == 0 }) { return true }
    if bound.count == wire.count { return bound == wire }
    guard dualStack, bound.count == 16, wire.count == 4,
      let mapped = ipv4MappedBytes(bound)
    else { return false }
    return mapped == wire
  }

  private func groupMatch(_ destination: [UInt8]) -> Bool {
    groups.contains(destination)
      || (destination.count == 4 && groups.contains(ipv4MappedAddress(destination)))
  }

  func matches(_ d: Datagram, _ bytes: [UInt8], _ iface: UInt64) -> Bool {
    let width = d.family == .v4 ? 4 : 16
    let start = d.family == .v4 ? 12 : 8
    let source = Array(bytes[start..<(start + width)])
    let destination = Array(bytes[(start + width)..<(start + 2 * width)])
    let multicast =
      d.family == .v4 ? destination[0] & 0xf0 == 0xe0 : destination[0] == 0xff
    // Multicast delivery always requires membership, bound or not: the
    // group join is the receiver's only declaration of interest, matching
    // IP_ADD_MEMBERSHIP semantics. Unicast falls to the local binding.
    let localMatch =
      multicast
      ? groupMatch(destination)
      : surfaceMatch(local, wire: destination) || groupMatch(destination)
    let familyMatch = d.family == family || (family == .v6 && dualStack && d.family == .v4)
    return familyMatch && d.destinationPort == port
      && (interfaceId == 0 || interfaceId == iface) && (peerPort == 0 || peerPort == d.sourcePort)
      && surfaceMatch(peer, wire: source)
      && localMatch
  }
  /// Hop limit for a datagram to `destination` when the route offers
  /// `routeHops`: multicast destinations use the endpoint's option,
  /// unicast uses the route's value unchanged.
  public func effectiveHops(destination: [UInt8], routeHops: UInt8) -> UInt8 {
    guard !destination.isEmpty else { return routeHops }
    let multicast =
      family == .v4 ? destination[0] & 0xf0 == 0xe0 : destination[0] == 0xff
    return multicast ? multicastTtl : routeHops
  }
  /// Join a multicast group. The address must be multicast for the endpoint
  /// family — 224/4 for IPv4, ff00/8 for IPv6 — and joins are idempotent.
  /// The owner reports membership on the wire (IGMP/MLD) separately.
  @discardableResult public mutating func join(_ group: [UInt8]) -> Bool {
    let width = family == .v4 ? 4 : 16
    guard group.count == width, !closed else { return false }
    let multicast =
      family == .v4 ? group[0] & 0xf0 == 0xe0 : group[0] == 0xff
    guard multicast else { return false }
    if groups.contains(group) { return true }
    guard groups.count < 64 else { return false }
    groups.append(group)
    return true
  }
  /// Leave a joined group. Leaving a group never joined is a no-op success.
  @discardableResult public mutating func leave(_ group: [UInt8]) -> Bool {
    guard let i = groups.firstIndex(of: group) else { return true }
    groups.remove(at: i)
    return true
  }

  public mutating func shutdown(_ cancel: (RegisteredReceive) -> Void) {
    closed = true
    while count > 0 {
      cancel(receives[first])
      first = (first + 1) % limit
      count -= 1
    }
  }

  public init(process: UInt64, family: IpFamily, port: UInt16, limit: Int) {
    self.process = process
    self.family = family
    self.port = port
    self.limit = limit
  }
}
