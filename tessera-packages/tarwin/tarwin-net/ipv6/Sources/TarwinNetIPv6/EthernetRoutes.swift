/// On-link prefixes and the default gateways of one Ethernet link.
///
/// Allocation-free (decisions NET-036, NET-090). Every fact lives in words
/// the owner supplies. A destination's longest matching prefix is found by
/// probing a keyed exact-prefix index once for each prefix length present,
/// longest first; the cost is bounded by the address family's width and
/// never grows with the number of unrelated prefixes. Duplicate declaration
/// of one prefix is a reference count, preserving the link's configuration
/// semantics, while the prefix itself is stored once.
///
/// Storage layout, in 64-bit words:
///   0 prefix capacity, 1 gateway-valid bits (1 IPv4, 2 IPv6),
///   2 the IPv4 gateway's high word, 3...4 the IPv6 gateway,
///   5...7 unused; then how many prefixes have each length (33 words for
///   IPv4, 129 for IPv6) and a bitmap of the lengths in use (one word for
///   IPv4, three for IPv6); the exact-prefix index (`FlowTable`); one
///   reference-count word per prefix slot.
/// Copies of this value name the same storage.
public struct EthernetRouteTable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let flows: FlowTable
  private let referencesAt: Int

  private static let header = 8
  private static let lengthWords = 33 + 129
  private static let countsAt = header
  private static let bitmapAt = header + lengthWords
  private static let flowsAt = bitmapAt + 4

  /// The largest table one storage can be formatted for. This is far above
  /// a link's prefix inventory and keeps the storage arithmetic exact.
  public static var capacityLimit: Int { 1 << 20 }

  private static func parts(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return FlowTable.storageWords(capacity: capacity)
  }

  /// Words of storage a table of `capacity` distinct prefixes needs; nil
  /// for a capacity outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard let flowWords = parts(capacity: capacity) else { return nil }
    return flowsAt + flowWords + capacity
  }

  /// Format `storage` as an empty table whose exact-prefix index hashes
  /// under `key`. The owner draws the key from its entropy source. Nil when
  /// the capacity is out of range or the storage is short.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    key: (UInt64, UInt64)
  ) {
    guard let flowWords = Self.parts(capacity: capacity),
      storage.count >= Self.flowsAt + flowWords + capacity
    else { return nil }
    let referencesAt = Self.flowsAt + flowWords
    // Invariant: the length test above proves the header, length state and
    // reference words all lie inside `storage`; the FlowTable formatter
    // proves and initializes its own range.
    for i in 0..<Self.flowsAt { storage[i] = 0 }
    for i in referencesAt..<referencesAt + capacity { storage[i] = 0 }
    storage[0] = UInt64(capacity)
    guard
      let flows = FlowTable(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[Self.flowsAt..<referencesAt]),
        capacity: capacity, key: key)
    else { return nil }
    words = storage
    self.flows = flows
    self.referencesAt = referencesAt
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1,
      storage[0] <= UInt64(Self.capacityLimit), storage[1] & ~3 == 0
    else { return nil }
    let capacity = Int(storage[0])
    guard let flowWords = Self.parts(capacity: capacity),
      storage.count >= Self.flowsAt + flowWords + capacity
    else { return nil }
    let referencesAt = Self.flowsAt + flowWords
    guard
      let flows = FlowTable(
        attaching: UnsafeMutableBufferPointer(
          rebasing: storage[Self.flowsAt..<referencesAt])),
      flows.capacity == capacity
    else { return nil }
    words = storage
    self.flows = flows
    self.referencesAt = referencesAt
  }

  public var capacity: Int { Int(words[0]) }
  /// Distinct prefixes held. Duplicate declarations share one entry.
  public var count: Int { flows.count }

  private static func mask(_ bits: Int) -> UInt64 {
    if bits <= 0 { return 0 }
    if bits >= 64 { return UInt64.max }
    return UInt64.max << UInt64(64 - bits)
  }

  /// `address` with every bit after the first `bits` cleared. An IPv4
  /// address lies in the top four bytes of `high`, so one mask serves both
  /// families.
  private static func masked(_ address: NetAddress, bits: Int) -> NetAddress {
    let high = address.high & mask(min(bits, 64))
    if !address.isV6 { return NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32)) }
    return NetAddress(v6High: high, low: bits > 64 ? address.low & mask(bits - 64) : 0)
  }

  private static func flow(prefix: NetAddress, length: Int) -> TcpFlow {
    TcpFlow(
      local: prefix, remote: NetAddress.unspecified(prefix.family),
      localPort: UInt16(length), remotePort: 0)
  }

  private func countLength(v6: Bool, _ length: Int, by change: Int) {
    let at = Self.countsAt + (v6 ? 33 + length : length)
    let bitmap = Self.bitmapAt + (v6 ? 1 + length / 64 : 0)
    let bit: UInt64 = 1 << UInt64(v6 ? length % 64 : length)
    if change > 0 {
      words[at] += 1
      words[bitmap] |= bit
    } else {
      words[at] -= 1
      if words[at] == 0 { words[bitmap] &= ~bit }
    }
  }

  /// Declare `prefix`/`length` on-link once more. The prefix must be in
  /// canonical form (host bits clear), the same rule the hosted link has
  /// always applied. False, changing nothing, when the length is invalid,
  /// the spelling is not canonical, the table is full, or the reference
  /// count would overflow.
  @discardableResult
  public func add(prefix: NetAddress, length: Int) -> Bool {
    let width = prefix.count * 8
    guard length >= 0, length <= width else { return false }
    let canonical = Self.masked(prefix, bits: length)
    guard canonical == prefix else { return false }
    let flow = Self.flow(prefix: canonical, length: length)
    if let id = flows.find(flow), let slot = flows.slot(of: id) {
      guard words[referencesAt + slot] < UInt64.max else { return false }
      words[referencesAt + slot] += 1
      return true
    }
    guard let id = flows.insert(flow), let slot = flows.slot(of: id) else { return false }
    words[referencesAt + slot] = 1
    countLength(v6: prefix.isV6, length, by: 1)
    return true
  }

  /// Remove one declaration of `prefix`/`length`. False when it is not
  /// declared; the table changes only when every check has passed.
  @discardableResult
  public func remove(prefix: NetAddress, length: Int) -> Bool {
    let width = prefix.count * 8
    guard length >= 0, length <= width else { return false }
    let canonical = Self.masked(prefix, bits: length)
    guard canonical == prefix,
      let id = flows.find(Self.flow(prefix: canonical, length: length)),
      let slot = flows.slot(of: id)
    else { return false }
    let at = referencesAt + slot
    if words[at] > 1 {
      words[at] -= 1
      return true
    }
    words[at] = 0
    guard flows.remove(id) == slot else {
      preconditionFailure("route index disagrees with its slots")
    }
    countLength(v6: prefix.isV6, length, by: -1)
    return true
  }

  /// Whether exactly this prefix declaration is present.
  public func contains(prefix: NetAddress, length: Int) -> Bool {
    guard length >= 0, length <= prefix.count * 8 else { return false }
    return flows.find(Self.flow(prefix: prefix, length: length)) != nil
  }

  /// The length of the longest declared on-link prefix covering `address`,
  /// or nil when none covers it. Every probe is an exact keyed lookup; the
  /// loop reads only lengths at least one prefix has.
  public func onLinkLength(_ address: NetAddress) -> Int? {
    func probe(_ length: Int) -> Int? {
      let prefix = Self.masked(address, bits: length)
      return flows.find(Self.flow(prefix: prefix, length: length)) != nil ? length : nil
    }
    if !address.isV6 {
      var lengths = words[Self.bitmapAt]
      while lengths != 0 {
        let bit = 63 - lengths.leadingZeroBitCount
        if let found = probe(bit) { return found }
        lengths &= ~(UInt64(1) << UInt64(bit))
      }
      return nil
    }
    var word = 3
    while word >= 1 {
      var lengths = words[Self.bitmapAt + word]
      while lengths != 0 {
        let bit = 63 - lengths.leadingZeroBitCount
        let length = (word - 1) * 64 + bit
        if let found = probe(length) { return found }
        lengths &= ~(UInt64(1) << UInt64(bit))
      }
      word -= 1
    }
    return nil
  }

  /// Set or clear the gateway of one family. A gateway must be a usable
  /// unicast next hop of that family; nil clears it.
  @discardableResult
  public func setGateway(family: IpFamily, _ address: NetAddress?) -> Bool {
    if let address {
      guard address.family == family, validNextHop(address) else { return false }
      if family == .v4 {
        words[2] = address.high
        words[1] |= 1
      } else {
        words[3] = address.high
        words[4] = address.low
        words[1] |= 2
      }
    } else if family == .v4 {
      words[1] &= ~1
    } else {
      words[1] &= ~2
    }
    return true
  }

  /// The configured gateway of one family, if one is set.
  public func gateway(_ family: IpFamily) -> NetAddress? {
    if family == .v4 {
      guard words[1] & 1 != 0 else { return nil }
      return NetAddress(v4: UInt32(truncatingIfNeeded: words[2] >> 32))
    }
    guard words[1] & 2 != 0 else { return nil }
    return NetAddress(v6High: words[3], low: words[4])
  }
}
