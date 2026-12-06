/// IPv6 address classification and source selection. Addresses remain the
/// inline `NetAddress` values of `NetBytes.swift`; these operations inspect
/// them without allocating or consulting global state.

extension NetAddress {
  /// IPv6 loopback, ::1.
  public var isLoopbackV6: Bool { isV6 && high == 0 && low == 1 }

  /// IPv6 unique-local unicast, fc00::/7.
  public var isUniqueLocalV6: Bool { isV6 && high >> 57 == 0x7e }

  /// Deprecated IPv6 site-local unicast, fec0::/10. RFC 6724 retains its
  /// scope because existing deployments may still carry it.
  public var isSiteLocalV6: Bool { isV6 && high >> 54 == 0x3fb }

  /// RFC 6724's comparable scope. IPv6 multicast uses its scope field;
  /// loopback and link-local unicast are link-local scope, deprecated
  /// site-local unicast is site scope, and every other unicast (including
  /// unique-local and transition forms) is global scope. IPv4 loopback and
  /// auto-configuration addresses are link-local scope; other IPv4 addresses
  /// are global scope.
  public var rfc6724Scope: Int {
    if isV6 {
      if isMulticast { return Int(self[1] & 0x0f) }
      if isLoopbackV6 || isLinkLocalV6 { return 2 }
      if isSiteLocalV6 { return 5 }
      return 14
    }
    if self[0] == 127 || (self[0] == 169 && self[1] == 254) { return 2 }
    return 14
  }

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

/// The two facts an RFC 6724 policy-table lookup supplies.
public struct IPv6AddressPolicyFacts: Equatable, Sendable {
  public let precedence: UInt8
  public let label: UInt8

  public init(precedence: UInt8, label: UInt8) {
    self.precedence = precedence
    self.label = label
  }
}

/// RFC 6724's default policy table. Composition may override or extend it
/// with a policy table object; these rows are the normative fallback every
/// lookup starts from. The table lookup represents IPv4 as ::ffff/96 exactly
/// as RFC 6724 requires.
public enum IPv6DefaultAddressPolicy {
  private static func mask(_ bits: Int) -> UInt64 {
    bits == 64 ? UInt64.max : UInt64.max << UInt64(64 - bits)
  }

  private static func matches(
    _ address: NetAddress, high baseHigh: UInt64, low baseLow: UInt64, length: Int
  ) -> Bool {
    if length == 0 { return true }
    if length <= 64 {
      return address.high & mask(length) == baseHigh & mask(length)
    }
    guard address.high == baseHigh else { return false }
    let lowBits = length - 64
    return lowBits == 0 || address.low & mask(lowBits) == baseLow & mask(lowBits)
  }

  /// The policy facts of an IPv4 or IPv6 address. IPv4 input is evaluated in
  /// its IPv4-mapped IPv6 spelling; every address matches ::/0, so a lookup
  /// always has an answer.
  public static func facts(for address: NetAddress) -> IPv6AddressPolicyFacts {
    let mapped = address.isV6 ? address : address.v4Mapped ?? address
    if matches(mapped, high: 0, low: 1, length: 128) {
      return IPv6AddressPolicyFacts(precedence: 50, label: 0)
    }
    if matches(mapped, high: 0, low: 0xffff_0000_0000, length: 96) {
      return IPv6AddressPolicyFacts(precedence: 35, label: 4)
    }
    if matches(mapped, high: 0, low: 0, length: 96) {
      return IPv6AddressPolicyFacts(precedence: 1, label: 3)
    }
    if matches(mapped, high: 0x2001_0000_0000_0000, low: 0, length: 32) {
      return IPv6AddressPolicyFacts(precedence: 5, label: 5)
    }
    if matches(mapped, high: 0x2002_0000_0000_0000, low: 0, length: 16) {
      return IPv6AddressPolicyFacts(precedence: 30, label: 2)
    }
    if matches(mapped, high: 0xfec0_0000_0000_0000, low: 0, length: 10) {
      return IPv6AddressPolicyFacts(precedence: 1, label: 11)
    }
    if matches(mapped, high: 0x3ffe_0000_0000_0000, low: 0, length: 16) {
      return IPv6AddressPolicyFacts(precedence: 1, label: 12)
    }
    if matches(mapped, high: 0xfc00_0000_0000_0000, low: 0, length: 7) {
      return IPv6AddressPolicyFacts(precedence: 3, label: 13)
    }
    return IPv6AddressPolicyFacts(precedence: 40, label: 1)
  }
}

/// One address the composition may choose as the source of an outgoing
/// IPv6 packet. The candidate is already valid at the time of selection;
/// lifetime expiry itself belongs to the address table.
public struct IPv6SourceCandidate: Equatable, Sendable {
  public let address: NetAddress
  public let prefixLength: UInt8
  /// False is RFC 4862's deprecated state. Loopback and transition forms
  /// are always preferred by RFC 6724 when the composition models them.
  public let preferred: Bool
  /// RFC 8981 temporary addresses are preferred by RFC 6724 rule 7 unless
  /// the invoking application reverses that preference.
  public let temporary: Bool
  /// The composition's interface index; source selection can prefer the
  /// interface the route uses without knowing what interfaces are.
  public let interface: UInt32
  /// Mobile-IP home-address fact for RFC 6724 rule 4. An ordinary host
  /// leaves both mobility facts false.
  public let home: Bool
  /// Mobile-IP care-of-address fact for RFC 6724 rule 4.
  public let careOf: Bool
  /// Whether the selected next-hop advertised this candidate's prefix. Nil
  /// means the composition does not track RFC 6724 rule 5.5, in which case
  /// that rule ties exactly as the RFC permits.
  public let advertisedByNextHop: Bool?

  public init?(
    address: NetAddress, prefixLength: UInt8, preferred: Bool = true, temporary: Bool = false,
    interface: UInt32 = 0, home: Bool = false, careOf: Bool = false,
    advertisedByNextHop: Bool? = nil
  ) {
    // Loopback is not ordinary unicast, but it is the only valid candidate
    // for a loopback destination and RFC 6724 explicitly treats it as a
    // preferred address. Multicast and the unspecified address are the only
    // forms RFC 6724 excludes from every candidate set.
    guard address.isV6, !address.isUnspecified, !address.isMulticast, prefixLength <= 128
    else { return nil }
    self.address = address
    self.prefixLength = prefixLength
    self.preferred = preferred
    self.temporary = temporary
    self.interface = interface
    self.home = home
    self.careOf = careOf
    self.advertisedByNextHop = advertisedByNextHop
  }
}

/// RFC 6724 source-address selection. The pairwise rules are applied in
/// their normative order: same address, appropriate scope, preferred over
/// deprecated, home/care-of, outgoing interface, next-hop-advertised prefix,
/// matching policy label, temporary preference and longest matching prefix
/// capped by the source's own prefix length. The first candidate wins ties,
/// which RFC 6724 leaves implementation-specific.
public enum IPv6SourceSelection {
  private static func commonPrefix(_ candidate: IPv6SourceCandidate, _ destination: NetAddress)
    -> Int
  {
    min(
      candidate.address.commonV6PrefixLength(with: destination), Int(candidate.prefixLength))
  }

  /// RFC 6724 rule 4 as a three-way answer: positive prefers the left-hand
  /// candidate, negative the right-hand candidate, zero a tie. The exact RFC
  /// rule is partial for addresses with neither mobility fact; those cases
  /// deliberately remain tied rather than inventing an ordering.
  private static func mobilityOrder(
    _ leftHome: Bool, _ leftCare: Bool, _ rightHome: Bool, _ rightCare: Bool
  ) -> Int {
    let leftBoth = leftHome && leftCare
    let rightBoth = rightHome && rightCare
    if leftBoth != rightBoth { return leftBoth ? 1 : -1 }
    let leftOnlyHome = leftHome && !leftCare
    let leftOnlyCare = !leftHome && leftCare
    let rightOnlyHome = rightHome && !rightCare
    let rightOnlyCare = !rightHome && rightCare
    if leftOnlyHome && rightOnlyCare { return 1 }
    if leftOnlyCare && rightOnlyHome { return -1 }
    return 0
  }

  /// True when `candidate` is a better source for `destination` than
  /// `current`. `preferTemporary` and `preferHome` are the invoking
  /// application's RFC 5014-style reversals of rules 7 and 4.
  public static func better(
    candidate: IPv6SourceCandidate, than current: IPv6SourceCandidate,
    destination: NetAddress, outgoingInterface: UInt32? = nil,
    preferTemporary: Bool = true, preferHome: Bool = true,
    policy table: IPv6AddressPolicyTable? = nil
  ) -> Bool {
    // Rule 1: prefer the same address.
    if (candidate.address == destination) != (current.address == destination) {
      return candidate.address == destination
    }

    // Rule 2: prefer appropriate scope. This is the RFC's pairwise rule,
    // not a coarse reachability score: when both scopes are usable for the
    // destination, the smaller sufficient scope wins.
    let candidateScope = candidate.address.rfc6724Scope
    let currentScope = current.address.rfc6724Scope
    let destinationScope = destination.rfc6724Scope
    if candidateScope < currentScope {
      return candidateScope >= destinationScope
    }
    if currentScope < candidateScope {
      return currentScope < destinationScope
    }

    // Rule 3: avoid deprecated addresses.
    if candidate.preferred != current.preferred { return candidate.preferred }

    // Rule 4: prefer home addresses unless the invoking application asked
    // for care-of addresses.
    var mobility = mobilityOrder(
      candidate.home, candidate.careOf, current.home, current.careOf)
    if !preferHome { mobility = -mobility }
    if mobility != 0 { return mobility > 0 }

    // Rule 5: prefer the outgoing interface.
    if let outgoingInterface {
      let candidateInterface = candidate.interface == outgoingInterface
      let currentInterface = current.interface == outgoingInterface
      if candidateInterface != currentInterface { return candidateInterface }
    }

    // Rule 5.5: prefer a prefix advertised by the selected next-hop when
    // the composition tracks that fact for both candidates. Unknown facts
    // tie; the RFC makes the rule conditional on tracking them.
    if let candidateNextHop = candidate.advertisedByNextHop,
      let currentNextHop = current.advertisedByNextHop,
      candidateNextHop != currentNextHop
    {
      return candidateNextHop
    }

    // Rule 6: prefer matching policy labels. The default table is the
    // normative fallback; richer composition tables layer over it.
    let destinationLabel = IPv6DefaultAddressPolicy.facts(for: destination, policy: table).label
    let candidateLabel = IPv6DefaultAddressPolicy.facts(for: candidate.address, policy: table).label
    let currentLabel = IPv6DefaultAddressPolicy.facts(for: current.address, policy: table).label
    if (candidateLabel == destinationLabel) != (currentLabel == destinationLabel) {
      return candidateLabel == destinationLabel
    }

    // Rule 7: prefer temporary addresses unless reversed by the caller.
    if candidate.temporary != current.temporary {
      return preferTemporary ? candidate.temporary : !candidate.temporary
    }

    // Rule 8: longest matching prefix, capped by each source address's own
    // prefix length as RFC 6724 §2.2 defines CommonPrefixLen.
    let candidateMatch = commonPrefix(candidate, destination)
    let currentMatch = commonPrefix(current, destination)
    return candidateMatch > currentMatch
  }

  /// Choose the best source from the caller's candidate set. Candidate-set
  /// construction (which interface and zone are eligible) belongs to the
  /// composition; every candidate supplied here is ordered by the RFC rules.
  /// Nil means the destination is not an IPv6 destination or the candidate
  /// set is empty.
  public static func choose<C: Collection>(
    destination: NetAddress, outgoingInterface: UInt32? = nil,
    preferTemporary: Bool = true, preferHome: Bool = true, candidates: C,
    policy table: IPv6AddressPolicyTable? = nil
  ) -> IPv6SourceCandidate? where C.Element == IPv6SourceCandidate {
    guard destination.isV6, !destination.isUnspecified else { return nil }
    var best: IPv6SourceCandidate?
    for candidate in candidates {
      if let current = best {
        if better(
          candidate: candidate, than: current, destination: destination,
          outgoingInterface: outgoingInterface, preferTemporary: preferTemporary,
          preferHome: preferHome, policy: table)
        { best = candidate }
      } else {
        best = candidate
      }
    }
    return best
  }
}
