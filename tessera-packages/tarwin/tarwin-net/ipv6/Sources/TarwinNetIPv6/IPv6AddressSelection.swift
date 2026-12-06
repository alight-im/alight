/// One row of an RFC 6724 policy table. Rows are canonical prefixes plus
/// the precedence and label the policy lookup supplies to both source and
/// destination address selection.
public struct IPv6AddressPolicyRow: Equatable, Sendable {
  public let prefix: IPv6Prefix
  public let precedence: UInt8
  public let label: UInt8

  public init?(prefix: IPv6Prefix, precedence: UInt8, label: UInt8) {
    self.prefix = prefix
    self.precedence = precedence
    self.label = label
  }

  public init?(base: NetAddress, length: UInt8, precedence: UInt8, label: UInt8) {
    guard let prefix = IPv6Prefix(base: base, length: length) else { return nil }
    self.init(prefix: prefix, precedence: precedence, label: label)
  }
}

/// A composable RFC 6724 policy table in owner-supplied fixed words. Rows
/// are kept sorted by descending prefix length, so lookup returns the
/// longest matching row without a second best-match pass. Insertion or
/// removal can reorder storage inside the table but never allocates, and a
/// full table refuses a new distinct prefix before changing any row.
///
/// The table is intentionally small configuration memory, not packet-path
/// inventory: capacity is bounded, explicit and fixed by the composition.
/// Lookup cost is proportional to policy rows before the first match, not
/// to traffic, neighbors, interfaces or destination history.
///
/// Storage layout: word 0 live rows, word 1 capacity, then five words per
/// row — canonical base high, canonical base low, length, packed precedence
/// and label, and a reserved word kept zero for format evolution.
public struct IPv6AddressPolicyTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2
  private static let rowWords = 5
  private static let rowBaseHigh = 0
  private static let rowBaseLow = 1
  private static let rowLength = 2
  private static let rowFacts = 3

  /// Policy tables are configuration, and RFC 6724 lookup must remain a
  /// bounded packet-path operation. 1024 rows is far beyond practiced host
  /// policy while keeping malformed composition arithmetic inside memory.
  public static var capacityLimit: Int { 1024 }

  /// Words needed for at most `capacity` rows; nil when capacity is zero
  /// or beyond the table's explicit configuration bound.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= capacityLimit else { return nil }
    return header + capacity * rowWords
  }

  /// Format `storage` as an empty policy table. Nil when it does not cover
  /// the exact capacity layout.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed else {
      return nil
    }
    words = storage
    for index in 0..<needed { words[index] = 0 }
    words[1] = UInt64(capacity)
  }

  /// Attach storage already formatted as a policy table. Nil when its
  /// header is inconsistent with the supplied memory.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] > 0,
      storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }

  private func rowBase(_ row: Int) -> Int { Self.header + row * Self.rowWords }
  private func rowLength(_ row: Int) -> UInt64 { words[rowBase(row) + Self.rowLength] }

  private func row(_ index: Int) -> IPv6AddressPolicyRow {
    let at = rowBase(index)
    let facts = words[at + Self.rowFacts]
    guard
      let row = IPv6AddressPolicyRow(
        base: NetAddress(v6High: words[at + Self.rowBaseHigh], low: words[at + Self.rowBaseLow]),
        length: UInt8(truncatingIfNeeded: words[at + Self.rowLength]),
        precedence: UInt8(truncatingIfNeeded: facts >> 8),
        label: UInt8(truncatingIfNeeded: facts))
    else { preconditionFailure() }
    return row
  }

  private func write(_ row: IPv6AddressPolicyRow, at index: Int) {
    let at = rowBase(index)
    words[at + Self.rowBaseHigh] = row.prefix.base.high
    words[at + Self.rowBaseLow] = row.prefix.base.low
    words[at + Self.rowLength] = UInt64(row.prefix.length)
    words[at + Self.rowFacts] = UInt64(row.precedence) << 8 | UInt64(row.label)
    words[at + 4] = 0
  }

  private func exactRow(of prefix: IPv6Prefix) -> Int? {
    for index in 0..<count {
      let candidate = row(index)
      if candidate.prefix == prefix { return index }
    }
    return nil
  }

  /// Insert `row` or replace the facts of its exact prefix. Rows remain
  /// sorted by descending prefix length; equal lengths keep insertion order,
  /// which is unobservable because their prefixes are distinct. False,
  /// changing nothing, means the table is already full of other prefixes.
  @discardableResult
  public func insert(_ row: IPv6AddressPolicyRow) -> Bool {
    if let existing = exactRow(of: row.prefix) {
      write(row, at: existing)
      return true
    }
    guard count < capacity else { return false }
    var at = count
    while at > 0, rowLength(at - 1) < UInt64(row.prefix.length) {
      let previous = self.row(at - 1)
      write(previous, at: at)
      at -= 1
    }
    write(row, at: at)
    words[0] += 1
    return true
  }

  /// Remove the exact prefix. False means it was absent. Later rows shift
  /// within the fixed memory; no prefix's facts change.
  @discardableResult
  public func remove(prefix: IPv6Prefix) -> Bool {
    guard let found = exactRow(of: prefix) else { return false }
    for index in found..<(count - 1) {
      let next = row(index + 1)
      write(next, at: index)
    }
    let last = rowBase(count - 1)
    for word in 0..<Self.rowWords { words[last + word] = 0 }
    words[0] -= 1
    return true
  }

  /// Visit rows in lookup order: longest prefix first. The order is exact
  /// because it decides which row answers overlapping prefixes.
  public func forEach(_ body: (IPv6AddressPolicyRow) -> Void) {
    for index in 0..<count { body(row(index)) }
  }

  /// Move every row into empty compatible storage. False, changing nothing,
  /// when the destination cannot hold the live rows or is not empty.
  @discardableResult
  public func move(into other: IPv6AddressPolicyTable) -> Bool {
    guard other.count == 0, other.capacity >= count,
      other.words.baseAddress != words.baseAddress
    else { return false }
    forEach { row in
      guard other.insert(row) else { preconditionFailure() }
    }
    let needed = Self.header + capacity * Self.rowWords
    words[0] = 0
    for index in Self.header..<needed { words[index] = 0 }
    return true
  }

  /// The facts of the longest row covering `address`. IPv4 input is
  /// evaluated in the IPv4-mapped IPv6 spelling exactly as RFC 6724's
  /// default table requires. Nil means no row covers the address; callers
  /// decide whether the RFC default table is their fallback.
  public func facts(for input: NetAddress) -> IPv6AddressPolicyFacts? {
    guard let address = input.isV6 ? input : input.v4Mapped else { return nil }
    for index in 0..<count {
      let row = row(index)
      if row.prefix.contains(address) {
        return IPv6AddressPolicyFacts(precedence: row.precedence, label: row.label)
      }
    }
    return nil
  }
}

extension IPv6DefaultAddressPolicy {
  /// Policy facts under a composition table with the RFC default table as
  /// fallback. A custom row therefore extends or replaces a same-prefix
  /// default row; a table that intends to replace the whole policy includes
  /// its own catch-all row rather than accidentally losing the fallback.
  public static func facts(
    for address: NetAddress, policy table: IPv6AddressPolicyTable?
  ) -> IPv6AddressPolicyFacts {
    if let table, let facts = table.facts(for: address) { return facts }
    return facts(for: address)
  }
}

/// One destination/source pair RFC 6724 destination selection may order.
/// The candidate is already usable: reachability, scope-zone eligibility
/// and source existence are candidate-set construction rather than pairwise
/// ordering. `usesTransition` is composition evidence for rule 7 because
/// transition reachability is a property of how the pair will be carried,
/// not merely of one address prefix; nil means unknown and ties.
public struct IPv6DestinationCandidate: Equatable, Sendable {
  public let destination: NetAddress
  public let source: IPv6SourceCandidate
  public let usesTransition: Bool?

  public init?(
    destination: NetAddress, source: IPv6SourceCandidate, usesTransition: Bool? = nil
  ) {
    guard destination.isV6, !destination.isUnspecified, !destination.isMulticast
    else { return nil }
    self.destination = destination
    self.source = source
    self.usesTransition = usesTransition
  }
}

/// RFC 6724 destination-address selection. The pairwise rules are applied
/// in normative order after unusable destinations have been excluded by
/// candidate construction: matching scope, preferred source, home/care-of,
/// matching label, higher destination precedence, native transport,
/// smaller destination scope, longest matching prefix and stable order.
/// The first candidate wins ties, as the RFC permits.
public enum IPv6DestinationSelection {
  private static func facts(
    _ address: NetAddress, _ table: IPv6AddressPolicyTable?
  ) -> IPv6AddressPolicyFacts {
    IPv6DefaultAddressPolicy.facts(for: address, policy: table)
  }

  private static func commonPrefix(
    source: IPv6SourceCandidate, destination: NetAddress
  ) -> Int {
    min(
      source.address.commonV6PrefixLength(with: destination), Int(source.prefixLength))
  }

  /// RFC 6724 rule 4 for a pair of source mobility facts. Positive prefers
  /// the first pair, negative the second, zero a tie. `preferHome` is the
  /// RFC 5014-style application reversal shared with source selection.
  private static func mobilityOrder(
    _ left: IPv6DestinationCandidate, _ right: IPv6DestinationCandidate, preferHome: Bool
  ) -> Int {
    let leftBoth = left.source.home && left.source.careOf
    let rightBoth = right.source.home && right.source.careOf
    var order = 0
    if leftBoth != rightBoth {
      order = leftBoth ? 1 : -1
    } else {
      let leftOnlyHome = left.source.home && !left.source.careOf
      let leftOnlyCare = !left.source.home && left.source.careOf
      let rightOnlyHome = right.source.home && !right.source.careOf
      let rightOnlyCare = !right.source.home && right.source.careOf
      if leftOnlyHome && rightOnlyCare { order = 1 }
      if leftOnlyCare && rightOnlyHome { order = -1 }
    }
    return preferHome ? order : -order
  }

  /// True when `candidate` is a better destination/source pair than
  /// `current`. Rule 1 is candidate-set construction: neither value may be
  /// unusable. Rule 10 is stable order, so this function is false on a tie.
  public static func better(
    candidate: IPv6DestinationCandidate, than current: IPv6DestinationCandidate,
    policy table: IPv6AddressPolicyTable? = nil, preferHome: Bool = true
  ) -> Bool {
    // Rule 2: prefer a pair whose source and destination scopes match.
    let candidateScopeMatch =
      candidate.source.address.rfc6724Scope == candidate.destination.rfc6724Scope
    let currentScopeMatch =
      current.source.address.rfc6724Scope == current.destination.rfc6724Scope
    if candidateScopeMatch != currentScopeMatch { return candidateScopeMatch }

    // Rule 3: avoid a deprecated source address.
    if candidate.source.preferred != current.source.preferred {
      return candidate.source.preferred
    }

    // Rule 4: prefer a home address unless the application reversed it.
    let mobility = mobilityOrder(candidate, current, preferHome: preferHome)
    if mobility != 0 { return mobility > 0 }

    // Rule 5: prefer matching source and destination policy labels.
    let candidateSourceFacts = facts(candidate.source.address, table)
    let currentSourceFacts = facts(current.source.address, table)
    let candidateDestinationFacts = facts(candidate.destination, table)
    let currentDestinationFacts = facts(current.destination, table)
    let candidateLabelMatch = candidateSourceFacts.label == candidateDestinationFacts.label
    let currentLabelMatch = currentSourceFacts.label == currentDestinationFacts.label
    if candidateLabelMatch != currentLabelMatch { return candidateLabelMatch }

    // Rule 6: prefer the destination with higher policy precedence.
    if candidateDestinationFacts.precedence != currentDestinationFacts.precedence {
      return candidateDestinationFacts.precedence > currentDestinationFacts.precedence
    }

    // Rule 7: prefer native transport over a transition mechanism. Unknown
    // transport evidence ties; composition must not invent either fact.
    if let candidateTransition = candidate.usesTransition,
      let currentTransition = current.usesTransition,
      candidateTransition != currentTransition
    {
      return !candidateTransition
    }

    // Rule 8: prefer the smaller destination scope.
    let candidateScope = candidate.destination.rfc6724Scope
    let currentScope = current.destination.rfc6724Scope
    if candidateScope != currentScope { return candidateScope < currentScope }

    // Rule 9: prefer the longer matching source/destination prefix, using
    // the RFC's cap at the source address's own prefix length.
    let candidateMatch = commonPrefix(
      source: candidate.source, destination: candidate.destination)
    let currentMatch = commonPrefix(
      source: current.source, destination: current.destination)
    return candidateMatch > currentMatch
  }

  /// Choose the best usable destination/source pair. Nil means the caller
  /// supplied no candidates; unusable destinations should already have been
  /// excluded and therefore do not silently win or poison ordering here.
  public static func choose<C: Collection>(
    candidates: C, policy table: IPv6AddressPolicyTable? = nil,
    preferHome: Bool = true
  ) -> IPv6DestinationCandidate? where C.Element == IPv6DestinationCandidate {
    var best: IPv6DestinationCandidate?
    for candidate in candidates {
      if let current = best {
        if better(candidate: candidate, than: current, policy: table, preferHome: preferHome) {
          best = candidate
        }
      } else {
        best = candidate
      }
    }
    return best
  }
}
