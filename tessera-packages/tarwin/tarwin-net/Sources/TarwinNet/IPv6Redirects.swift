/// ICMPv6 Redirect validation and a bounded host redirect cache (RFC 4861
/// §8). Redirects are exact-destination host facts: they never widen into a
/// prefix route, and the fixed-capacity cache evicts the oldest fact when a
/// link churns through more destinations than the owner chose to retain.
///
/// Allocation-free (decision NET-036). All redirect state lives in words the
/// owner supplies; lookup is one keyed exact-destination probe, insertion
/// and eviction are constant-time list operations, and nothing scans the
/// destinations held.

/// A validated ICMPv6 Redirect message carried in one Ethernet/IPv6 frame.
/// The message is wire-valid, but a host still owes RFC 4861's first-hop
/// check: use `accept(_:firstHop:)`, or compare `source` with the router the
/// destination was actually using before installing it.
public struct IPv6Redirect: Equatable, Sendable {
  /// Link-local source of the redirecting router.
  public let source: NetAddress
  /// Where packets for `destination` should go next.
  public let target: NetAddress
  /// The exact destination this redirect concerns.
  public let destination: NetAddress
  /// The target's link address when its option was present.
  public let targetLink: LinkAddress?
  /// True when the target is the destination itself: the destination is an
  /// on-link host. False means the target is a better first-hop router and
  /// is therefore link-local.
  public var destinationIsOnLink: Bool { target == destination }
}

/// Parse and validate the ICMPv6 Redirect in an Ethernet frame. Nil for any
/// RFC 4861 §8.1 validation failure: the source is not link-local, hop limit
/// is not 255, the checksum or code is wrong, the ICMP message is shorter
/// than the fixed redirect body, either address is multicast, the target is
/// neither the destination nor a link-local router, or options do not fill
/// the message exactly with nonzero unit lengths. Padding beyond the IPv6
/// payload is link padding and is ignored.
public func parseIPv6Redirect(_ frame: PacketBytes) -> IPv6Redirect? {
  guard frame.count >= 94, word(frame, 12) == 0x86dd, frame[14] >> 4 == 6,
    frame[20] == 58, frame[21] == 255, frame[54] == 137, frame[55] == 0
  else { return nil }
  let messageBytes = Int(word(frame, 18))
  guard messageBytes >= 40, messageBytes <= frame.count - 54,
    ndSum(frame, messageBytes) == 65_535,
    let source = NetAddress(frame, at: 22, family: .v6),
    let target = NetAddress(frame, at: 62, family: .v6),
    let destination = NetAddress(frame, at: 78, family: .v6)
  else { return nil }
  guard source.isLinkLocalV6, validNextHop(source), destination.isUnicastV6,
    !target.isMulticast, validNextHop(target),
    target == destination || target.isLinkLocalV6
  else { return nil }

  var cursor = 94
  let end = 54 + messageBytes
  var targetLink: LinkAddress?
  while cursor < end {
    guard end - cursor >= 2 else { return nil }
    let optionBytes = Int(frame[cursor + 1]) * 8
    guard optionBytes > 0, optionBytes <= end - cursor else { return nil }
    if frame[cursor] == 2 {
      guard targetLink == nil, optionBytes == 8,
        let link = LinkAddress(frame, at: cursor + 2), link.isUnicast
      else { return nil }
      targetLink = link
    }
    cursor += optionBytes
  }
  return IPv6Redirect(
    source: source, target: target, destination: destination, targetLink: targetLink)
}

/// What installing a redirect yields for one exact destination.
public struct IPv6RedirectTarget: Equatable, Sendable {
  public let target: NetAddress
  public let targetLink: LinkAddress?
  /// True when packets resolve the destination itself; false when `target`
  /// is a better first-hop router.
  public let destinationIsOnLink: Bool
}

/// A fixed-capacity exact-destination redirect cache. Redirects have no RFC
/// lifetime of their own: a newer redirect replaces an older one, an owner
/// discards the cache on link/interface epoch change, and capacity pressure
/// evicts the oldest redirect. That eviction is the explicit fixed-profile
/// bound, not a scan or unbounded timeout machinery.
///
/// Storage layout, in 64-bit words:
///   0 first redirect slot + 1 (0 none), 1 last redirect slot + 1,
///   2 formatted capacity, 3...7 unused; then the exact-destination
///   `FlowTable`; then one six-word entry per slot: target high, target low,
///   target link address plus presence bit 63, previous slot + 1, next
///   slot + 1, unused.
public struct IPv6RedirectCache {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let flows: FlowTable
  private let entries: Int

  private static var header: Int { 8 }
  private static var entryWords: Int { 6 }
  private static var hasLink: UInt64 { 1 << 63 }

  /// The capacity profile bound. Redirect state is host-link state, not an
  /// Internet-wide routing table.
  public static var capacityBound: Int { 1024 }

  private static func flowWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityBound else { return nil }
    return FlowTable.storageWords(capacity: capacity)
  }

  /// Words of storage needed for `capacity` exact destinations; nil outside
  /// 1...capacityBound.
  public static func storageWords(capacity: Int) -> Int? {
    guard let flowWords = flowWords(capacity: capacity) else { return nil }
    return header + flowWords + capacity * entryWords
  }

  /// Format `storage` as an empty cache. `key` keys exact-destination lookup
  /// and is drawn by the owner from its entropy source.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    key: (UInt64, UInt64)
  ) {
    guard let flowWords = Self.flowWords(capacity: capacity),
      storage.count >= Self.header + flowWords + capacity * Self.entryWords
    else { return nil }
    // Invariant: the length check above proves the header, FlowTable and
    // entry ranges disjointly fit in `storage`.
    for i in 0..<Self.header { storage[i] = 0 }
    storage[2] = UInt64(capacity)
    let entries = Self.header + flowWords
    for i in entries..<entries + capacity * Self.entryWords { storage[i] = 0 }
    guard
      let flows = FlowTable(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[Self.header..<Self.header + flowWords]),
        capacity: capacity, key: key)
    else { return nil }
    words = storage
    self.flows = flows
    self.entries = entries
  }

  /// Use `storage` a cache was formatted in with the same capacity. Nil
  /// when its header does not describe storage that fits.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[2] >= 1,
      storage[2] <= UInt64(Self.capacityBound)
    else { return nil }
    let capacity = Int(storage[2])
    guard let flowWords = Self.flowWords(capacity: capacity),
      storage.count >= Self.header + flowWords + capacity * Self.entryWords
    else { return nil }
    guard
      let flows = FlowTable(
        attaching: UnsafeMutableBufferPointer(
          rebasing: storage[Self.header..<Self.header + flowWords])),
      flows.capacity == capacity
    else { return nil }
    words = storage
    self.flows = flows
    entries = Self.header + flowWords
  }

  /// Exact destinations held.
  public var count: Int { flows.count }

  public var capacity: Int { flows.capacity }

  private static func key(_ destination: NetAddress) -> TcpFlow {
    TcpFlow(local: destination, remote: .unspecified(.v6), localPort: 0, remotePort: 0)
  }

  // Invariant for every accessor below: slot < capacity, and formatting or
  // attachment checked the full entry range.
  private func entry(_ slot: Int) -> Int { entries + slot * Self.entryWords }

  private func unlink(_ slot: Int) {
    let at = entry(slot)
    let previous = words[at + 3]
    let next = words[at + 4]
    if previous == 0 { words[0] = next } else { words[entry(Int(previous - 1)) + 4] = next }
    if next == 0 { words[1] = previous } else { words[entry(Int(next - 1)) + 3] = previous }
    words[at + 3] = 0
    words[at + 4] = 0
  }

  private func append(_ slot: Int) {
    let at = entry(slot)
    let last = words[1]
    words[at + 3] = last
    words[at + 4] = 0
    if last == 0 { words[0] = UInt64(slot + 1) } else {
      words[entry(Int(last - 1)) + 4] = UInt64(slot + 1)
    }
    words[1] = UInt64(slot + 1)
  }

  private func remove(_ slot: Int) {
    unlink(slot)
    if let id = flows.id(atSlot: slot) { _ = flows.remove(id) }
  }

  /// Whether `destination`/`target` can carry RFC 4861 redirect semantics.
  private static func valid(
    destination: NetAddress, target: NetAddress, targetLink: LinkAddress?
  ) -> Bool {
    destination.isUnicastV6 && validNextHop(target) && !target.isMulticast
      && (target == destination || target.isLinkLocalV6)
      && (targetLink?.isUnicast ?? true)
  }

  /// Install or replace the exact-destination fact. A repeated fact becomes
  /// newest; a full cache first evicts the oldest destination. False,
  /// changing nothing, when the target does not satisfy Redirect semantics.
  @discardableResult
  public func install(
    destination: NetAddress, target: NetAddress, targetLink: LinkAddress? = nil
  ) -> Bool {
    guard Self.valid(destination: destination, target: target, targetLink: targetLink) else {
      return false
    }
    let key = Self.key(destination)
    let slot: Int
    if let id = flows.find(key), let found = flows.slot(of: id) {
      slot = found
      unlink(slot)
    } else {
      if flows.count == capacity {
        guard words[0] != 0 else { return false }
        remove(Int(words[0] - 1))
      }
      guard let id = flows.insert(key), let inserted = flows.slot(of: id) else { return false }
      slot = inserted
    }
    let at = entry(slot)
    words[at] = target.high
    words[at + 1] = target.low
    words[at + 2] = (targetLink?.value ?? 0) | (targetLink == nil ? 0 : Self.hasLink)
    append(slot)
    return true
  }

  /// Parse `frame`, require RFC 4861's current-first-hop evidence and install
  /// the redirect it carries. Nil when the message is invalid, is not from
  /// `firstHop`, or its target cannot be installed. This function never
  /// installs a redirect from another router merely because that router is
  /// link-local.
  @discardableResult
  public func accept(_ frame: PacketBytes, firstHop: NetAddress) -> IPv6RedirectTarget? {
    guard let redirect = parseIPv6Redirect(frame), redirect.source == firstHop,
      install(
        destination: redirect.destination, target: redirect.target,
        targetLink: redirect.targetLink)
    else { return nil }
    return IPv6RedirectTarget(
      target: redirect.target, targetLink: redirect.targetLink,
      destinationIsOnLink: redirect.destinationIsOnLink)
  }

  /// The exact redirect held for `destination`, if any.
  public func lookup(_ destination: NetAddress) -> IPv6RedirectTarget? {
    guard destination.isUnicastV6, let id = flows.find(Self.key(destination)),
      let slot = flows.slot(of: id)
    else { return nil }
    let at = entry(slot)
    let linkWord = words[at + 2]
    return IPv6RedirectTarget(
      target: NetAddress(v6High: words[at], low: words[at + 1]),
      targetLink: linkWord & Self.hasLink == 0 ? nil : LinkAddress(linkWord),
      destinationIsOnLink: NetAddress(v6High: words[at], low: words[at + 1]) == destination)
  }

  /// Remove one exact redirect. False when none is held.
  @discardableResult
  public func remove(_ destination: NetAddress) -> Bool {
    guard let id = flows.find(Self.key(destination)), let slot = flows.slot(of: id) else {
      return false
    }
    remove(slot)
    return true
  }
}
