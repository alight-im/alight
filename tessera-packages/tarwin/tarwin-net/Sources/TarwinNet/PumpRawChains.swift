import TarwinNetIPv6
/// Fixed raw/ICMP tap demultiplexing chains of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-152). Input for one wire
/// family, transport protocol, interface generation and destination walks
/// the exact protocol/local buckets that can match the packet and nothing
/// else: a tap registered under another interface, epoch, family, protocol
/// or local binding is never even a cursor input. One tap koid occupies one
/// node in exactly one exact-key chain — a raw or ICMP endpoint has one
/// family, one effective protocol selector, one interface generation and
/// one bound local — and every chain is ordered by the registration ordinal
/// the pump assigns, so the four-way exact/wildcard merge the input path
/// performs reproduces original binding order without scanning unrelated
/// taps.
///
/// Exact keys are wider than one word — family, protocol, interface, epoch
/// and a sixteen-byte local — so the key index is an open-addressed table
/// probing the full key inline rather than a `WordMap`: it is kept at most
/// half full, closed by backward-shift deletion, and hashed with
/// SipHash-1-3 under a key the owner draws. Because every node joins
/// exactly one chain, distinct keys never outnumber live nodes, and key
/// capacity is node capacity: key insertion cannot refuse while a node
/// slot exists, which makes insertion a fixed-memory decision of the
/// capacity the owner formatted.
///
/// Endpoint koids are nonzero object identities, so zero is the empty-link
/// sentinel inside chain values. Copies of this value name the same
/// storage.
///
/// Storage layout, in 64-bit words:
///   0 node capacity, 1 live key count, 2 key index slot count,
///   3...4 the index hash key, 5...7 unused; then the node `WordMap` image
///   of seven value words a node — packed facts (bit zero set for IPv6,
///   protocol in bits 8...15, interface in bits 32...63), epoch, local
///   high and low, registration ordinal, previous and next chain links;
///   then the key index, seven words a slot: nonzero occupied flag,
///   packed facts, epoch, local high and low, chain head and chain tail.
public struct PumpRawChains {
  private let nodes: WordMap
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let nodeValueWords = 7
  private static let keyWords = 7

  private static let nodeFacts = 0
  private static let nodeEpoch = 1
  private static let nodeLocalHigh = 2
  private static let nodeLocalLow = 3
  private static let nodeOrder = 4
  private static let nodePrevious = 5
  private static let nodeNext = 6

  private static let keyOccupied = 0
  private static let keyFacts = 1
  private static let keyEpoch = 2
  private static let keyLocalHigh = 3
  private static let keyLocalLow = 4
  private static let keyHead = 5
  private static let keyTail = 6

  /// The largest simultaneous-tap geometry this mechanism formats. The
  /// bound is configuration memory discipline, not a protocol limit.
  public static var capacityLimit: Int { 1 << 20 }

  /// The smallest power of two that keeps `capacity` keys at most half
  /// full, and at least four. `capacity` is within 1...capacityLimit.
  private static func keySlots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  /// Pack one exact key's scalar facts: bit zero set for IPv6, the
  /// effective protocol selector in bits 8...15, the interface in bits
  /// 32...63.
  private static func facts(v6: Bool, protocolNumber: UInt8, interface: UInt32) -> UInt64 {
    (v6 ? 1 : 0) | (UInt64(protocolNumber) << 8) | (UInt64(interface) << 32)
  }

  private static func sectionWords(capacity: Int) -> (nodes: Int, keys: Int, total: Int)? {
    guard capacity > 0, capacity <= capacityLimit,
      let nodes = WordMap.storageWords(capacity: capacity, valueWords: nodeValueWords)
    else { return nil }
    let keys = keySlots(for: capacity) * keyWords
    guard nodes <= Int.max - keys, nodes + keys <= Int.max - header else { return nil }
    return (nodes, keys, header + nodes + keys)
  }

  /// Words needed for at most `capacity` simultaneous raw/ICMP taps.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// Format `storage` as empty raw-tap chains hashing under `key`, which
  /// the owner draws from its entropy source. Nil when the memory cannot
  /// hold the measured image or capacity is outside the configuration
  /// bound.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int,
    key: (UInt64, UInt64)
  ) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    for i in 0..<Self.header { storage[i] = 0 }
    storage[0] = UInt64(capacity)
    storage[2] = UInt64(Self.keySlots(for: capacity))
    storage[3] = key.0
    storage[4] = key.1
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    guard let nodes = WordMap(
      formatting: nodeStorage, capacity: capacity, valueWords: Self.nodeValueWords)
    else { return nil }
    self.nodes = nodes
    words = storage
    // Invariant: the key index is formatted empty because every word of
    // its occupied flags is zero.
    let indexBase = Self.header + sections.nodes
    for i in 0..<sections.keys { storage[indexBase + i] = 0 }
  }

  /// Attach storage already formatted as raw-tap chains. Nil when its
  /// capacity header, node image or key-index geometry does not fit the
  /// memory.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count > 0, storage[0] > 0, storage[0] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[0])
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      storage[2] == UInt64(Self.keySlots(for: capacity)), storage[1] <= storage[0],
      let base = storage.baseAddress
    else { return nil }
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    guard let nodes = WordMap(attaching: nodeStorage), nodes.valueWords == Self.nodeValueWords
    else { return nil }
    self.nodes = nodes
    words = storage
  }

  public var count: Int { nodes.count }
  public var capacity: Int { nodes.capacity }
  /// How many exact keys currently have a tap chain.
  public var chainedKeyCount: Int { Int(words[1]) }
  private var keySlots: Int { Int(words[2]) }
  private var indexBase: Int { Self.header + nodeSectionWords }
  private var nodeSectionWords: Int {
    // The node image's exact word count follows from capacity alone; both
    // initializers proved the storage holds it after the header.
    WordMap.storageWords(capacity: nodes.capacity, valueWords: Self.nodeValueWords) ?? 0
  }

  private func keySlot(_ indexSlot: Int) -> Int { indexBase + indexSlot * Self.keyWords }

  // Invariant for the index accessors below: index slots are below
  // `keySlots`, and both initializers proved the storage holds the index
  // after the node image.
  private func home(facts: UInt64, epoch: UInt64, high: UInt64, low: UInt64) -> Int {
    var sip = FlowTable.Sip(words[3], words[4])
    sip.absorb(facts)
    sip.absorb(epoch)
    sip.absorb(high)
    sip.absorb(low)
    // The length block: thirty-two bytes were absorbed.
    sip.absorb(32 << 56)
    return Int(sip.finish() & UInt64(keySlots - 1))
  }

  private func home(ofOccupied indexSlot: Int) -> Int {
    let s = keySlot(indexSlot)
    return home(
      facts: words[s + Self.keyFacts], epoch: words[s + Self.keyEpoch],
      high: words[s + Self.keyLocalHigh], low: words[s + Self.keyLocalLow])
  }

  private func matches(
    _ indexSlot: Int, facts: UInt64, epoch: UInt64, high: UInt64, low: UInt64
  ) -> Bool {
    let s = keySlot(indexSlot)
    return words[s + Self.keyFacts] == facts && words[s + Self.keyEpoch] == epoch
      && words[s + Self.keyLocalHigh] == high && words[s + Self.keyLocalLow] == low
  }

  /// The index slot of one exact key, or the empty slot its probe run
  /// ends at. The index is at most half full, so the probe ends.
  private func probeKey(
    facts: UInt64, epoch: UInt64, high: UInt64, low: UInt64
  ) -> (indexSlot: Int, found: Bool) {
    var indexSlot = home(facts: facts, epoch: epoch, high: high, low: low)
    while true {
      let s = keySlot(indexSlot)
      if words[s + Self.keyOccupied] == 0 { return (indexSlot, false) }
      if matches(indexSlot, facts: facts, epoch: epoch, high: high, low: low) {
        return (indexSlot, true)
      }
      indexSlot = (indexSlot + 1) & (keySlots - 1)
    }
  }

  /// Whether one more distinct tap koid can be admitted. Correct worker
  /// geometry checks endpoint admission before registration, so this is an
  /// explicit memory proof rather than a dynamic growth decision.
  public func canInsert(_ id: UInt64) -> Bool {
    nodes.contains(id) || nodes.count < nodes.capacity
  }

  /// Whether `id` currently occupies a tap node.
  public func contains(_ id: UInt64) -> Bool { nodes.contains(id) }

  /// The registration ordinal of one registered tap; nil when absent.
  public func order(of id: UInt64) -> UInt64? {
    guard let position = nodes.position(of: id) else { return nil }
    return nodes[position, Self.nodeOrder]
  }

  /// The first tap of one exact key's chain, or nil when the key has no
  /// chain.
  private func head(facts: UInt64, epoch: UInt64, high: UInt64, low: UInt64) -> UInt64? {
    let place = probeKey(facts: facts, epoch: epoch, high: high, low: low)
    guard place.found else { return nil }
    let head = words[keySlot(place.indexSlot) + Self.keyHead]
    return head == 0 ? nil : head
  }

  /// The tap after `id` in its chain, or nil at the tail. Nil is also the
  /// answer for an unregistered id; callers normally traverse from the
  /// head and therefore already know the node exists.
  private func next(after id: UInt64) -> UInt64? {
    guard let position = nodes.position(of: id) else { return nil }
    let next = nodes[position, Self.nodeNext]
    return next == 0 ? nil : next
  }

  /// Splice `id` into the chain of `indexSlot` ordered by its ordinal.
  /// Ordinals are unique across the pump, so the merge order the input
  /// path reproduces is total; the walk starts at the tail because a fresh
  /// registration almost always sorts last, while a replacement keeping
  /// its original ordinal lands where the array form placed it.
  private func linkSorted(_ id: UInt64, order: UInt64, into indexSlot: Int) {
    guard let nodePosition = nodes.position(of: id) else { preconditionFailure() }
    let s = keySlot(indexSlot)
    var cursor = words[s + Self.keyTail]
    var previous: UInt64 = 0
    while cursor != 0 {
      guard let cursorPosition = nodes.position(of: cursor) else { preconditionFailure() }
      if nodes[cursorPosition, Self.nodeOrder] < order {
        previous = cursor
        break
      }
      cursor = nodes[cursorPosition, Self.nodePrevious]
    }
    let next: UInt64
    if previous == 0 {
      next = words[s + Self.keyHead]
      words[s + Self.keyHead] = id
    } else {
      guard let previousPosition = nodes.position(of: previous) else { preconditionFailure() }
      next = nodes[previousPosition, Self.nodeNext]
      nodes[previousPosition, Self.nodeNext] = id
    }
    if next == 0 {
      words[s + Self.keyTail] = id
    } else {
      guard let nextPosition = nodes.position(of: next) else { preconditionFailure() }
      nodes[nextPosition, Self.nodePrevious] = id
    }
    nodes[nodePosition, Self.nodePrevious] = previous
    nodes[nodePosition, Self.nodeNext] = next
  }

  /// Take `id` out of the chain of `indexSlot`. The key slot itself is
  /// dropped, with backward-shift closing, when the chain becomes empty,
  /// so churn cannot degrade later lookup.
  private func unlink(_ id: UInt64, from indexSlot: Int) {
    guard let nodePosition = nodes.position(of: id) else { preconditionFailure() }
    let s = keySlot(indexSlot)
    let previous = nodes[nodePosition, Self.nodePrevious]
    let next = nodes[nodePosition, Self.nodeNext]
    if previous != 0 {
      guard let previousPosition = nodes.position(of: previous) else { preconditionFailure() }
      nodes[previousPosition, Self.nodeNext] = next
    } else {
      words[s + Self.keyHead] = next
    }
    if next != 0 {
      guard let nextPosition = nodes.position(of: next) else { preconditionFailure() }
      nodes[nextPosition, Self.nodePrevious] = previous
    } else {
      words[s + Self.keyTail] = previous
    }
    guard previous == 0, next == 0 else { return }
    // Close the gap: every later record of the same probe run moves back
    // when its home lies at or before the gap, so no probe ever meets an
    // empty slot before its key.
    var gap = indexSlot
    var slot = (gap + 1) & (keySlots - 1)
    while true {
      let r = keySlot(slot)
      if words[r + Self.keyOccupied] == 0 { break }
      let distance = (slot &- home(ofOccupied: slot)) & (keySlots - 1)
      if distance >= ((slot &- gap) & (keySlots - 1)) {
        let g = keySlot(gap)
        for i in 0..<Self.keyWords { words[g + i] = words[r + i] }
        gap = slot
      }
      slot = (slot + 1) & (keySlots - 1)
    }
    words[keySlot(gap) + Self.keyOccupied] = 0
    words[1] -= 1
  }

  /// Register `id` as one tap of the exact key spelled by its facts, with
  /// registration ordinal `order`. False, changing nothing, means the id
  /// is already registered or fixed node memory is full; key memory
  /// cannot refuse while a node slot exists,
  /// because distinct keys never outnumber live nodes.
  @discardableResult
  public func insert(
    _ id: UInt64, v6: Bool, protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    local: NetAddress, order: UInt64
  ) -> Bool {
    guard id != 0, local.isV6 == v6, !nodes.contains(id) else { return false }
    let facts = Self.facts(v6: v6, protocolNumber: protocolNumber, interface: interface)
    let place = probeKey(facts: facts, epoch: epoch, high: local.high, low: local.low)
    guard let nodePosition = nodes.insert(id) else { return false }
    nodes[nodePosition, Self.nodeFacts] = facts
    nodes[nodePosition, Self.nodeEpoch] = epoch
    nodes[nodePosition, Self.nodeLocalHigh] = local.high
    nodes[nodePosition, Self.nodeLocalLow] = local.low
    nodes[nodePosition, Self.nodeOrder] = order
    nodes[nodePosition, Self.nodePrevious] = 0
    nodes[nodePosition, Self.nodeNext] = 0
    if !place.found {
      // The key index is geometrically never full here: keys in use are
      // below live nodes, and the index holds one key per node capacity
      // at no more than half occupancy.
      guard words[1] < UInt64(capacity) else {
        _ = nodes.remove(id)
        return false
      }
      let s = keySlot(place.indexSlot)
      words[s + Self.keyOccupied] = 1
      words[s + Self.keyFacts] = facts
      words[s + Self.keyEpoch] = epoch
      words[s + Self.keyLocalHigh] = local.high
      words[s + Self.keyLocalLow] = local.low
      words[s + Self.keyHead] = 0
      words[s + Self.keyTail] = 0
      words[1] += 1
    }
    linkSorted(id, order: order, into: place.indexSlot)
    return true
  }

  /// Remove `id` from the chain it joined in constant time through its
  /// links, beside the probe of its key. False means it was absent.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool {
    guard let position = nodes.position(of: id) else { return false }
    let facts = nodes[position, Self.nodeFacts]
    let epoch = nodes[position, Self.nodeEpoch]
    let high = nodes[position, Self.nodeLocalHigh]
    let low = nodes[position, Self.nodeLocalLow]
    let place = probeKey(facts: facts, epoch: epoch, high: high, low: low)
    guard place.found else { preconditionFailure() }
    unlink(id, from: place.indexSlot)
    return nodes.remove(id)
  }

  /// Visit every tap that can match one input packet, in original
  /// registration order. The candidate keys are the exact and wildcard
  /// protocol selectors crossed with the exact and wildcard local
  /// bindings; buckets the input tuple collapses are skipped exactly as
  /// the endpoint contract spells them, and the four ordered chains merge
  /// by ordinal, so endpoints outside this input tuple never enter the
  /// traversal and unrelated taps cost nothing. The closure runs
  /// synchronously and must not mutate the chains.
  public func forEachCandidate(
    v6: Bool, protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    destination: NetAddress, _ body: (UInt64) -> Void
  ) {
    let wildcard = NetAddress.unspecified(destination.family)
    let destinationIsWildcard = destination.high == wildcard.high
      && destination.low == wildcard.low
    let exactFacts = Self.facts(v6: v6, protocolNumber: protocolNumber, interface: interface)
    let wildcardFacts = Self.facts(v6: v6, protocolNumber: 0, interface: interface)

    var heads: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    heads.0 =
      head(facts: exactFacts, epoch: epoch, high: destination.high, low: destination.low) ?? 0
    if !destinationIsWildcard {
      heads.1 = head(facts: exactFacts, epoch: epoch, high: wildcard.high, low: wildcard.low) ?? 0
    }
    if protocolNumber != 0 {
      heads.2 =
        head(facts: wildcardFacts, epoch: epoch, high: destination.high, low: destination.low) ?? 0
      if !destinationIsWildcard {
        heads.3 =
          head(facts: wildcardFacts, epoch: epoch, high: wildcard.high, low: wildcard.low) ?? 0
      }
    }

    // Constant-width merge of the four ordinal-ordered chains. A zero
    // cursor is an exhausted or collapsed bucket; the lowest ordinal
    // among the live cursors is next, however the buckets interleave.
    while heads.0 != 0 || heads.1 != 0 || heads.2 != 0 || heads.3 != 0 {
      var bestOrder = UInt64.max
      var bestBucket = -1
      if heads.0 != 0, let position = nodes.position(of: heads.0),
        nodes[position, Self.nodeOrder] < bestOrder
      {
        bestOrder = nodes[position, Self.nodeOrder]
        bestBucket = 0
      }
      if heads.1 != 0, let position = nodes.position(of: heads.1),
        nodes[position, Self.nodeOrder] < bestOrder
      {
        bestOrder = nodes[position, Self.nodeOrder]
        bestBucket = 1
      }
      if heads.2 != 0, let position = nodes.position(of: heads.2),
        nodes[position, Self.nodeOrder] < bestOrder
      {
        bestOrder = nodes[position, Self.nodeOrder]
        bestBucket = 2
      }
      if heads.3 != 0, let position = nodes.position(of: heads.3),
        nodes[position, Self.nodeOrder] < bestOrder
      {
        bestOrder = nodes[position, Self.nodeOrder]
        bestBucket = 3
      }
      switch bestBucket {
      case 0:
        body(heads.0)
        heads.0 = next(after: heads.0) ?? 0
      case 1:
        body(heads.1)
        heads.1 = next(after: heads.1) ?? 0
      case 2:
        body(heads.2)
        heads.2 = next(after: heads.2) ?? 0
      case 3:
        body(heads.3)
        heads.3 = next(after: heads.3) ?? 0
      default:
        return
      }
    }
  }

  /// Move every chain into empty compatible storage, preserving koids,
  /// exact keys and registration ordinals exactly: chain order is a fact
  /// of the ordinals rather than of insertion sequence, so reinserting
  /// the nodes rebuilds identical chains. `other` keeps its own hash key.
  /// False, changing nothing, when the destination cannot hold the live
  /// taps or is not empty. This table is empty afterwards.
  @discardableResult
  public func move(into other: PumpRawChains) -> Bool {
    guard other.count == 0, other.capacity >= count, other.words[1] == 0,
      other.words.baseAddress != words.baseAddress
    else { return false }
    nodes.forEachPosition { position in
      let id = nodes.key(at: position)
      let facts = nodes[position, Self.nodeFacts]
      // Insertion cannot refuse here: `other` is empty, holds node room
      // for every live tap checked above, key room is geometrically
      // impossible to exhaust before node room, and the ordinals and
      // koids of one live table never duplicate.
      let inserted = other.insert(
        id, v6: facts & 1 != 0, protocolNumber: UInt8(truncatingIfNeeded: facts >> 8),
        interface: UInt32(truncatingIfNeeded: facts >> 32),
        epoch: nodes[position, Self.nodeEpoch],
        local: localAddress(at: position),
        order: nodes[position, Self.nodeOrder])
      precondition(inserted)
    }
    nodes.removeAll()
    for indexSlot in 0..<keySlots { words[keySlot(indexSlot) + Self.keyOccupied] = 0 }
    words[1] = 0
    return true
  }

  private func localAddress(at position: Int) -> NetAddress {
    let facts = nodes[position, Self.nodeFacts]
    if facts & 1 != 0 {
      return NetAddress(
        v6High: nodes[position, Self.nodeLocalHigh], low: nodes[position, Self.nodeLocalLow])
    }
    return NetAddress(v4: UInt32(truncatingIfNeeded: nodes[position, Self.nodeLocalHigh] >> 32))
  }
}
