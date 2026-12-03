/// The binding of a datagram endpoint: which datagrams it takes, and the
/// receives posted on it.
///
/// Allocation-free (decisions NET-036, NET-057). The binding is an inline
/// value; the groups it joined and the receives posted on it live in words
/// the owner supplies and passes to the calls that need them.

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

/// The multicast groups joined on one endpoint, in join order. A group is
/// an address of the list's family; at most `limit` are held.
///
/// Storage layout, in 64-bit words: 0 the group count, with bit 32 set for
/// an IPv6 list; then two words a group (the address's high and low half).
/// Copies of this value name the same storage.
public struct DatagramGroups {
  private let words: UnsafeMutableBufferPointer<UInt64>

  /// The most groups one endpoint joins.
  public static var limit: Int { 64 }
  /// Words of storage a list needs.
  public static var storageWords: Int { 1 + 2 * limit }

  private static let v6Bit: UInt64 = 1 << 32

  /// Format `storage` as an empty list of `family` groups. Nil when the
  /// storage is shorter than `storageWords`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, family: IpFamily) {
    guard storage.count >= Self.storageWords else { return nil }
    words = storage
    words[0] = family == .v6 ? Self.v6Bit : 0
  }

  /// Use `storage` a list was formatted in. Nil when its header does not
  /// describe a list that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.storageWords, storage[0] & ~Self.v6Bit <= UInt64(Self.limit)
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0] & ~Self.v6Bit) }
  public var family: IpFamily { words[0] & Self.v6Bit != 0 ? .v6 : .v4 }

  /// The group joined `index` joins after the oldest one still held.
  public func group(at index: Int) -> NetAddress {
    precondition(index >= 0 && index < count, "group index out of range")
    // Invariant: `index < count <= limit`, and the storage holds `limit`
    // groups after the header (both initializers checked its length).
    let high = words[1 + 2 * index]
    return family == .v6
      ? NetAddress(v6High: high, low: words[2 + 2 * index])
      : NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32))
  }

  private func index(of group: NetAddress) -> Int? {
    guard group.family == family else { return nil }
    var index = 0
    while index < count {
      if words[1 + 2 * index] == group.high && words[2 + 2 * index] == group.low { return index }
      index += 1
    }
    return nil
  }

  public func contains(_ group: NetAddress) -> Bool { index(of: group) != nil }

  /// Add `group`. True when it is held afterwards (also when it already
  /// was); false, changing nothing, for an address that is not a multicast
  /// address of the list's family or when the list is full.
  public func join(_ group: NetAddress) -> Bool {
    guard group.family == family, group.isMulticast else { return false }
    if contains(group) { return true }
    guard count < Self.limit else { return false }
    words[1 + 2 * count] = group.high
    words[2 + 2 * count] = group.low
    words[0] += 1
    return true
  }

  /// Remove `group`, keeping the order of the others. False when it was
  /// not held.
  public func leave(_ group: NetAddress) -> Bool {
    guard var index = index(of: group) else { return false }
    while index + 1 < count {
      words[1 + 2 * index] = words[3 + 2 * index]
      words[2 + 2 * index] = words[4 + 2 * index]
      index += 1
    }
    words[0] -= 1
    return true
  }
}

/// The receives posted on one endpoint and not yet completed, oldest first.
///
/// Storage layout, in 64-bit words: 0 the limit, 1 the slot of the oldest
/// receive, 2 how many are held; then five words a slot (process, key,
/// memory, offset, length). Copies of this value name the same storage.
public struct ReceivePosts {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3
  private static let slotWords = 5

  /// The most receives one endpoint can be formatted to hold.
  public static var limitBound: Int { 1 << 32 }

  /// Words of storage for `limit` posted receives; nil for a limit outside
  /// 0...limitBound.
  public static func storageWords(limit: Int) -> Int? {
    guard limit >= 0, limit <= limitBound else { return nil }
    return header + limit * slotWords
  }

  /// Format `storage` as holding no receive. Nil when the storage is
  /// shorter than `storageWords(limit:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, limit: Int) {
    guard let needed = Self.storageWords(limit: limit), storage.count >= needed else { return nil }
    words = storage
    words[0] = UInt64(limit)
    words[1] = 0
    words[2] = 0
  }

  /// Use `storage` receives were formatted in. Nil when its header does
  /// not describe posts that fit the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] <= UInt64(Self.limitBound),
      let needed = Self.storageWords(limit: Int(storage[0])), storage.count >= needed,
      storage[2] <= storage[0], storage[1] < max(storage[0], 1)
    else { return nil }
    words = storage
  }

  public var limit: Int { Int(words[0]) }
  public var count: Int { Int(words[2]) }
  public var isEmpty: Bool { words[2] == 0 }

  // Invariant for the accessors below: `first < limit` and
  // `count <= limit` (kept by every mutation, checked on attach), so a
  // slot computed modulo `limit` lies inside the storage.
  private func slot(_ offset: Int) -> Int {
    Self.header + ((Int(words[1]) + offset) % limit) * Self.slotWords
  }

  /// The receive posted `offset` posts after the oldest one held.
  public func receive(at offset: Int) -> RegisteredReceive {
    precondition(offset >= 0 && offset < count, "posted receive out of range")
    let s = slot(offset)
    return RegisteredReceive(
      process: words[s], key: words[s + 1], memory: words[s + 2], offset: words[s + 3],
      length: UInt32(truncatingIfNeeded: words[s + 4]))
  }

  func holds(key: UInt64) -> Bool {
    var offset = 0
    while offset < count {
      if words[slot(offset) + 1] == key { return true }
      offset += 1
    }
    return false
  }

  /// Hold `receive` as the newest. The caller checked there is room.
  func append(_ receive: RegisteredReceive) {
    precondition(count < limit, "posted receives are full")
    let s = slot(count)
    words[s] = receive.process
    words[s + 1] = receive.key
    words[s + 2] = receive.memory
    words[s + 3] = receive.offset
    words[s + 4] = UInt64(receive.length)
    words[2] += 1
  }

  /// Drop the oldest receive.
  func removeFirst() {
    precondition(count > 0, "no posted receive")
    words[1] = UInt64((Int(words[1]) + 1) % limit)
    words[2] -= 1
  }
}

/// Per bound UDP endpoint; peer matching and policy are checked before a
/// posted receive can be consumed. The VM pins exactly the registered range;
/// teardown owns the unpin. Publish completions under the port credit
/// contract.
public struct DatagramBinding: Equatable, Sendable {
  public let process: UInt64
  public let family: IpFamily
  public let port: UInt16
  /// The local address the endpoint is bound to; nil, like the family's
  /// unspecified address, takes every local destination. The unspecified
  /// address is not a wire address: output paths resolve it against the
  /// interface inventory before encoding.
  public var local: NetAddress?
  /// The peer a connected endpoint takes datagrams from; nil for any.
  public var peer: NetAddress?
  public var peerPort: UInt16 = 0
  public var interfaceId: UInt64 = 0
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
  public var closed = false

  public init(process: UInt64, family: IpFamily, port: UInt16) {
    self.process = process
    self.family = family
    self.port = port
  }

  private func surfaceMatch(_ bound: NetAddress?, wire: NetAddress) -> Bool {
    guard let bound, !bound.isUnspecified else { return true }
    if bound.family == wire.family { return bound == wire }
    guard dualStack, let mapped = bound.mappedV4 else { return false }
    return mapped == wire
  }

  /// Whether the datagram `d`, decoded from the IP packet `bytes` that
  /// arrived on `interface`, is this endpoint's. `groups` are the groups
  /// the endpoint joined; nil for an endpoint that joined none.
  public func matches(
    _ d: Datagram, _ bytes: PacketBytes, interface: UInt64, groups: DatagramGroups?
  ) -> Bool {
    let start = d.family == .v4 ? 12 : 8
    let width = d.family == .v4 ? 4 : 16
    guard let source = NetAddress(bytes, at: start, family: d.family),
      let destination = NetAddress(bytes, at: start + width, family: d.family)
    else { return false }
    let joined = groups?.contains(destination) ?? false
    // Multicast delivery always requires membership, bound or not: the
    // group join is the receiver's only declaration of interest, matching
    // IP_ADD_MEMBERSHIP semantics. Unicast falls to the local binding.
    let localMatch = destination.isMulticast ? joined : surfaceMatch(local, wire: destination) || joined
    let familyMatch = d.family == family || (family == .v6 && dualStack && d.family == .v4)
    return familyMatch && d.destinationPort == port
      && (interfaceId == 0 || interfaceId == interface)
      && (peerPort == 0 || peerPort == d.sourcePort)
      && surfaceMatch(peer, wire: source) && localMatch
  }

  /// Hop limit for a datagram to `destination` when the route offers
  /// `routeHops`: multicast destinations use the endpoint's option,
  /// unicast uses the route's value unchanged.
  public func effectiveHops(destination: NetAddress?, routeHops: UInt8) -> UInt8 {
    guard let destination, destination.isMulticast else { return routeHops }
    return multicastTtl
  }

  /// Join a multicast group of the endpoint's family: 224/4 for IPv4,
  /// ff00/8 for IPv6. Joins are idempotent. The owner reports membership
  /// on the wire (IGMP/MLD) separately.
  public func join(_ group: NetAddress, in groups: DatagramGroups) -> Bool {
    guard !closed, groups.family == family else { return false }
    return groups.join(group)
  }

  /// Leave a joined group. Leaving a group never joined succeeds.
  public func leave(_ group: NetAddress, in groups: DatagramGroups) -> Bool {
    _ = groups.leave(group)
    return true
  }

  /// Post a receive. `pinWritable(process, memory, offset, length)` pins
  /// the range; a refused pin, a full ring, a repeated key or a receive of
  /// another process posts nothing.
  public func post(
    _ r: RegisteredReceive, to posts: ReceivePosts,
    _ pinWritable: (UInt64, UInt64, UInt64, UInt32) -> Bool
  ) -> Bool {
    if closed || r.process != process || r.memory == 0 || r.key == 0 || r.length == 0
      || posts.count >= posts.limit || UInt64(r.length - 1) > 0xffff_ffff_ffff_ffff - r.offset
      || posts.holds(key: r.key)
    {
      return false
    }
    if !pinWritable(process, r.memory, r.offset, r.length) { return false }
    posts.append(r)
    return true
  }

  /// Deliver the UDP datagram of the IP packet `bytes` into the oldest
  /// posted receive. `writePinned(receive, bytes, payloadOffset, length)`
  /// copies into the pinned range and `done(receive, written, copied)`
  /// publishes its completion.
  public func deliver(
    _ bytes: PacketBytes, interface: UInt64, posts: ReceivePosts, groups: DatagramGroups?,
    _ permitted: (UInt64, UInt64, PacketBytes) -> Bool,
    _ writePinned: (RegisteredReceive, PacketBytes, Int, Int) -> Bool,
    _ done: (RegisteredReceive, UInt32, Bool) -> Void
  ) -> ReceiveResult {
    if closed { return .noMatch }
    guard case .accepted(let d) = decodeUdp(bytes),
      matches(d, bytes, interface: interface, groups: groups)
    else { return .noMatch }
    if !permitted(process, interface, bytes) { return .policyDenied }
    if posts.isEmpty { return .wouldBlock }
    let r = posts.receive(at: 0)
    let n = d.length > Int(r.length) ? Int(r.length) : d.length
    let copied = writePinned(r, bytes, d.payload, n)
    posts.removeFirst()
    done(r, copied ? UInt32(n) : 0, copied)
    return copied ? .delivered(UInt32(n)) : .fault
  }

  /// Close the endpoint, handing every posted receive to `cancel`, oldest
  /// first.
  public mutating func shutdown(_ posts: ReceivePosts, _ cancel: (RegisteredReceive) -> Void) {
    closed = true
    while !posts.isEmpty {
      cancel(posts.receive(at: 0))
      posts.removeFirst()
    }
  }
}

/// A userspace NetAddress record, copied once before the caller may reuse
/// it.
public struct PeerAddress: Equatable, Sendable {
  public let address: NetAddress
  public let port: UInt16
  public let scope: UInt32

  public init?(address: NetAddress, port: UInt16, scope: UInt32 = 0) {
    guard port != 0, address.isV6 || scope == 0 else { return nil }
    self.address = address
    self.port = port
    self.scope = scope
  }

  /// LibTessera §15.2: scalar fields little-endian, address octets in
  /// network order. Nil for a record of another size or with a reserved
  /// field set.
  public init?(record: PacketBytes) {
    guard record.count == 32, record[0] <= 1, record.isZero(1, 3), record[6] <= 1,
      record[7] == 0, record.isZero(28, 4), record[0] == 1 || record.isZero(12, 12)
    else { return nil }
    var scope: UInt32 = 0
    var i = 0
    while i < 4 {
      scope |= UInt32(record[24 + i]) << (i * 8)
      i += 1
    }
    guard (scope != 0) == (record[6] != 0),
      let address = NetAddress(record, at: 8, family: record[0] == 0 ? .v4 : .v6)
    else { return nil }
    self.init(address: address, port: UInt16(record[4]) | UInt16(record[5]) << 8, scope: scope)
  }
}
