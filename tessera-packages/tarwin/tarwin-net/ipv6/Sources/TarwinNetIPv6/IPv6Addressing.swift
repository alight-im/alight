/// IPv6 address classification and source selection. Addresses remain the
/// inline `NetAddress` values of `NetBytes.swift`; these operations inspect
/// them without allocating or consulting global state.

extension NetAddress {
  /// IPv6 loopback, ::1.
  public var isLoopbackV6: Bool { isV6 && high == 0 && low == 1 }

  /// IPv6 unique-local unicast, fc00::/7.
  public var isUniqueLocalV6: Bool { isV6 && high >> 57 == 0x7e }

  /// IPv6 unicast that may be a source or destination of an ordinary
  /// packet. Documentation and reserved ranges are not special here: the
  /// network stack carries them exactly as routing policy says.
  public var isUnicastV6: Bool {
    isV6 && !isUnspecified && !isMulticast && !isLoopbackV6
  }

  /// The scope field of an IPv6 multicast address; nil for non-multicast.
  /// RFC 4291 values include interface-local 1, link-local 2, admin-local 4,
  /// site-local 5, organization-local 8 and global 14. Unknown values are
  /// returned as their number so forwarding policy can reject or carry them
  /// explicitly rather than reinterpret them.
  public var multicastScopeV6: UInt8? {
    guard isV6, isMulticast else { return nil }
    return self[1] & 0x0f
  }

  /// A solicited-node multicast address, ff02::1:ff00:0000/104.
  public var isSolicitedNodeMulticastV6: Bool {
    isV6 && high == 0xff02_0000_0000_0000
      && low & 0xffff_ffff_ff00_0000 == 0x0000_0001_ff00_0000
  }

  /// The 24 low-order bits a solicited-node multicast address shares with
  /// its target; nil outside that form.
  public var solicitedNodeSuffixV6: UInt32? {
    guard isSolicitedNodeMulticastV6 else { return nil }
    return UInt32(truncatingIfNeeded: low & 0xff_ffff)
  }

  /// The solicited-node multicast address of this unicast target; nil for
  /// an address that cannot be a neighbor-discovery target.
  public var solicitedNodeMulticastV6: NetAddress? {
    guard isV6, !isUnspecified, !isMulticast else { return nil }
    return NetAddress(
      v6High: 0xff02_0000_0000_0000,
      low: 0x0000_0001_ff00_0000 | (low & 0xff_ffff))
  }

  /// The number of leading bits both IPv6 addresses share. Non-IPv6 input
  /// never compares equal by accident; mixed families have no common prefix.
  public func commonV6PrefixLength(with other: NetAddress) -> Int {
    guard isV6, other.isV6 else { return 0 }
    let highDifferent = high ^ other.high
    if highDifferent != 0 { return highDifferent.leadingZeroBitCount }
    let lowDifferent = low ^ other.low
    return 64 + lowDifferent.leadingZeroBitCount
  }
}

/// An IPv6 prefix in canonical form: bits past `length` are zero in `base`.
public struct IPv6Prefix: Equatable, Sendable {
  public let base: NetAddress
  public let length: UInt8

  /// Nil when `address` is not IPv6 or `length` is over 128.
  public init?(base address: NetAddress, length: UInt8) {
    guard address.isV6, length <= 128 else { return nil }
    var high = address.high
    var low = address.low
    if length < 64 {
      let kept = Int(length)
      high = kept == 0 ? 0 : high & (UInt64.max << (64 - kept))
      low = 0
    } else if length < 128 {
      let kept = Int(length) - 64
      low = kept == 0 ? 0 : low & (UInt64.max << (64 - kept))
    }
    base = NetAddress(v6High: high, low: low)
    self.length = length
  }

  /// Whether `address` lies inside the prefix.
  public func contains(_ address: NetAddress) -> Bool {
    guard address.isV6 else { return false }
    return base.commonV6PrefixLength(with: address) >= Int(length)
  }

  /// The prefix of `length` over `address`, discarding host bits.
  public static func network(of address: NetAddress, length: UInt8) -> IPv6Prefix? {
    IPv6Prefix(base: address, length: length)
  }
}

/// One address the composition may choose as the source of an outgoing
/// IPv6 packet. The candidate is already valid at the time of selection;
/// lifetime expiry itself belongs to the address table.
public struct IPv6SourceCandidate: Equatable, Sendable {
  public let address: NetAddress
  public let prefixLength: UInt8
  /// False is RFC 4862's deprecated state.
  public let preferred: Bool
  /// RFC 8981 temporary addresses are preferred by RFC 6724 rule 7.
  public let temporary: Bool
  /// The composition's interface index; source selection can prefer the
  /// interface the route uses without knowing what interfaces are.
  public let interface: UInt32

  public init?(
    address: NetAddress, prefixLength: UInt8, preferred: Bool = true, temporary: Bool = false,
    interface: UInt32 = 0
  ) {
    guard address.isUnicastV6, prefixLength <= 128 else { return nil }
    self.address = address
    self.prefixLength = prefixLength
    self.preferred = preferred
    self.temporary = temporary
    self.interface = interface
  }
}

/// RFC 6724 source-address selection for the facts Tarwin's IPv6 host stack
/// has. Rules that need policy-table labels or care-of/home addresses are
/// composition inputs rather than guessed here; the implemented ordering is
/// exact for the remaining host facts: same address, scope, deprecated
/// state, outgoing interface, temporary preference and longest matching
/// prefix. The first candidate wins ties, making selection deterministic.
public enum IPv6SourceSelection {
  private static func scope(of address: NetAddress) -> Int {
    if address.isLoopbackV6 { return 1 }
    if address.isLinkLocalV6 { return 2 }
    if address.isUniqueLocalV6 { return 3 }
    return 4
  }

  /// Zero means unusable for this destination; larger is closer. Link-local
  /// and loopback destinations are strict. A multicast destination accepts a
  /// unicast candidate whose scope is at least the multicast scope, with the
  /// same link-local exception every multicast scope shares on one link.
  private static func scopeScore(candidate: NetAddress, destination: NetAddress) -> Int {
    if destination.isLoopbackV6 { return candidate.isLoopbackV6 ? 4 : 0 }
    if destination.isLinkLocalV6 { return candidate.isLinkLocalV6 ? 4 : 0 }
    if destination.isMulticast {
      let required = Int(destination.multicastScopeV6 ?? 0)
      let offered = scope(of: candidate)
      if required <= 2 { return candidate.isLinkLocalV6 ? 4 : 0 }
      return offered >= min(required, 4) ? 3 : 1
    }
    if destination.isUniqueLocalV6 {
      if candidate.isUniqueLocalV6 { return 4 }
      return candidate.isLinkLocalV6 || candidate.isLoopbackV6 ? 0 : 2
    }
    if candidate.isLinkLocalV6 || candidate.isLoopbackV6 { return 1 }
    return candidate.isUniqueLocalV6 ? 3 : 4
  }

  /// True when `candidate` is a better source for `destination` than
  /// `current`. Both must already have passed `IPv6SourceCandidate.init`.
  public static func better(
    candidate: IPv6SourceCandidate, than current: IPv6SourceCandidate,
    destination: NetAddress, outgoingInterface: UInt32? = nil
  ) -> Bool {
    let candidateScope = scopeScore(candidate: candidate.address, destination: destination)
    let currentScope = scopeScore(candidate: current.address, destination: destination)
    if candidateScope != currentScope { return candidateScope > currentScope }
    if candidate.preferred != current.preferred { return candidate.preferred }
    if let outgoingInterface {
      let candidateInterface = candidate.interface == outgoingInterface
      let currentInterface = current.interface == outgoingInterface
      if candidateInterface != currentInterface { return candidateInterface }
    }
    if candidate.temporary != current.temporary { return candidate.temporary }
    let candidateMatch = candidate.address.commonV6PrefixLength(with: destination)
    let currentMatch = current.address.commonV6PrefixLength(with: destination)
    return candidateMatch > currentMatch
  }

  /// Choose the best usable source. Nil means no candidate is usable for
  /// the destination; callers fail closed rather than using peer evidence.
  public static func choose<C: Collection>(
    destination: NetAddress, outgoingInterface: UInt32? = nil, candidates: C
  ) -> IPv6SourceCandidate? where C.Element == IPv6SourceCandidate {
    guard destination.isV6, !destination.isUnspecified else { return nil }
    var best: IPv6SourceCandidate?
    for candidate in candidates {
      if destination.isUnicastV6, candidate.address == destination {
        return candidate
      }
      guard scopeScore(candidate: candidate.address, destination: destination) != 0 else {
        continue
      }
      if let current = best {
        if better(
          candidate: candidate, than: current, destination: destination,
          outgoingInterface: outgoingInterface)
        { best = candidate }
      } else {
        best = candidate
      }
    }
    return best
  }
}
