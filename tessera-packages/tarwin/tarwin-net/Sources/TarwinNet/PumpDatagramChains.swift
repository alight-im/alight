import TarwinNetIPv6
/// Fixed UDP demultiplexing chains of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-151). Input for one
/// destination family and port walks the registration-order chain of that
/// exact demultiplexing key and nothing else. One endpoint koid occupies one
/// node however many families its dual-stack binding joins, while each
/// family has independent intrusive links: replacement of the object does
/// not disturb ordering, removal follows the node's links, and unrelated
/// endpoints never enter a packet's traversal.
///
/// Endpoint koids are nonzero object identities, so zero is the empty-link
/// sentinel inside chain values. Copies of this value name the same storage.
public struct PumpDatagramChains {
  private let nodes: WordMap
  private let keys: WordMap

  private static let header = 1
  private static let nodeValueWords = 6
  private static let keyValueWords = 2
  private static let nodePort = 0
  private static let nodeFamilies = 1
  private static let nodePreviousV4 = 2
  private static let nodeNextV4 = 3
  private static let nodePreviousV6 = 4
  private static let nodeNextV6 = 5
  private static let keyHead = 0
  private static let keyTail = 1

  /// Membership bits of one node. These are storage spellings inside the
  /// kernel image, never wire numbers.
  public static var v4Mask: UInt64 { 1 }
  public static var v6Mask: UInt64 { 2 }

  /// The largest simultaneous-mailbox geometry this mechanism formats.
  /// The bound is configuration memory discipline, not a protocol limit.
  public static var capacityLimit: Int { 1 << 20 }

  /// One node can join both family chains, so exact-key capacity is twice
  /// mailbox capacity. That geometric proof makes key insertion impossible
  /// to refuse while a node slot exists; only mailbox capacity admits load.
  private static func keyCapacity(mailboxCapacity: Int) -> Int {
    mailboxCapacity * 2
  }

  private static func sectionWords(capacity: Int) -> (nodes: Int, keys: Int, total: Int)? {
    guard capacity > 0, capacity <= capacityLimit,
      let nodes = WordMap.storageWords(capacity: capacity, valueWords: nodeValueWords),
      let keys = WordMap.storageWords(
        capacity: keyCapacity(mailboxCapacity: capacity), valueWords: keyValueWords)
    else { return nil }
    guard nodes <= Int.max - keys, nodes + keys <= Int.max - header else { return nil }
    return (nodes, keys, header + nodes + keys)
  }

  /// Words needed for at most `capacity` simultaneous datagram mailboxes.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// The exact-key image key of one wire family and destination port. The
  /// port occupies the low sixteen bits and the IPv6 family sets bit sixteen,
  /// the same separation the pump's demultiplexing surface has always used.
  public static func demuxKey(family: IpFamily, port: UInt16) -> UInt64 {
    UInt64((family == .v4 ? UInt32(0) : 0x0001_0000) | UInt32(port))
  }

  private static func previousWord(_ family: IpFamily) -> Int {
    family == .v4 ? nodePreviousV4 : nodePreviousV6
  }

  private static func nextWord(_ family: IpFamily) -> Int {
    family == .v4 ? nodeNextV4 : nodeNextV6
  }

  /// Format `storage` as empty datagram chains. Nil when the memory cannot
  /// hold the measured image or capacity is outside the configuration bound.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    storage[0] = UInt64(capacity)
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    let keyStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.keys)
    guard let nodes = WordMap(
      formatting: nodeStorage, capacity: capacity, valueWords: Self.nodeValueWords),
      let keys = WordMap(
        formatting: keyStorage, capacity: Self.keyCapacity(mailboxCapacity: capacity),
        valueWords: Self.keyValueWords)
    else { return nil }
    self.nodes = nodes
    self.keys = keys
  }

  /// Attach storage already formatted as datagram chains. Nil when its
  /// capacity header or either exact-key layout does not fit the memory.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count > 0, storage[0] > 0, storage[0] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[0])
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    let keyStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.keys)
    guard let nodes = WordMap(attaching: nodeStorage), nodes.valueWords == Self.nodeValueWords,
      let keys = WordMap(attaching: keyStorage), keys.valueWords == Self.keyValueWords
    else { return nil }
    self.nodes = nodes
    self.keys = keys
  }

  public var count: Int { nodes.count }
  public var capacity: Int { nodes.capacity }
  /// How many family+port keys currently have a mailbox chain.
  public var chainedKeyCount: Int { keys.count }

  private func keyPosition(family: IpFamily, port: UInt16) -> Int? {
    keys.position(of: Self.demuxKey(family: family, port: port))
  }

  /// Whether one more distinct mailbox koid can be admitted. Correct worker
  /// geometry checks endpoint admission before registration, so this is an
  /// explicit memory proof rather than a dynamic growth decision.
  public func canInsert(_ id: UInt64) -> Bool {
    nodes.contains(id) || nodes.count < nodes.capacity
  }

  /// The first mailbox registered for one family and port, or nil when the
  /// exact key has no chain.
  public func head(family: IpFamily, port: UInt16) -> UInt64? {
    guard let position = keyPosition(family: family, port: port) else { return nil }
    let head = keys[position, Self.keyHead]
    return head == 0 ? nil : head
  }

  /// The mailbox after `id` in one family chain, or nil at the tail. Nil is
  /// also the answer for an unregistered id or a mailbox absent from that
  /// family; callers normally traverse from `head` and therefore already
  /// know the node and family membership exist.
  public func next(after id: UInt64, family: IpFamily) -> UInt64? {
    guard let position = nodes.position(of: id) else { return nil }
    let next = nodes[position, Self.nextWord(family)]
    return next == 0 ? nil : next
  }

  /// Visit one exact chain in registration order. The closure answers false
  /// to stop the traversal; it runs synchronously and must not mutate the
  /// chains. This is the input fast path's allocation-free candidate walk.
  public func forEach(family: IpFamily, port: UInt16, _ body: (UInt64) -> Bool) {
    var cursor = head(family: family, port: port)
    while let id = cursor {
      guard body(id) else { return }
      cursor = next(after: id, family: family)
    }
  }

  /// The port one registered node shares by every family it joined.
  public func port(of id: UInt64) -> UInt16? {
    guard let position = nodes.position(of: id) else { return nil }
    return UInt16(truncatingIfNeeded: nodes[position, Self.nodePort])
  }

  /// The family membership mask of one registered node.
  public func families(of id: UInt64) -> UInt64 {
    guard let position = nodes.position(of: id) else { return 0 }
    return nodes[position, Self.nodeFamilies]
  }

  /// Whether `id` currently occupies a mailbox node.
  public func contains(_ id: UInt64) -> Bool { nodes.contains(id) }

  /// Append `id` to the tail of one family chain. False means the chain's
  /// exact-key memory refused a novel key; once a key exists every operation
  /// below it is deterministic fixed-memory linking.
  private func link(_ id: UInt64, port: UInt16, family: IpFamily) -> Bool {
    let key = Self.demuxKey(family: family, port: port)
    let chainPosition: Int
    if let existing = keys.position(of: key) {
      chainPosition = existing
    } else {
      guard let inserted = keys.insert(key) else { return false }
      chainPosition = inserted
      keys[chainPosition, Self.keyHead] = 0
      keys[chainPosition, Self.keyTail] = 0
    }
    let tail = keys[chainPosition, Self.keyTail]
    if tail != 0 {
      guard let tailPosition = nodes.position(of: tail) else { preconditionFailure() }
      nodes[tailPosition, Self.nextWord(family)] = id
    }
    if keys[chainPosition, Self.keyHead] == 0 {
      keys[chainPosition, Self.keyHead] = id
    }
    keys[chainPosition, Self.keyTail] = id
    guard let nodePosition = nodes.position(of: id) else { preconditionFailure() }
    nodes[nodePosition, Self.previousWord(family)] = tail
    nodes[nodePosition, Self.nextWord(family)] = 0
    return true
  }

  /// Remove one family link of `id`. Empty chain records leave the exact-key
  /// index as well, so churn cannot degrade later lookup.
  private func unlink(_ id: UInt64, family: IpFamily) {
    guard let nodePosition = nodes.position(of: id) else { preconditionFailure() }
    let port = UInt16(truncatingIfNeeded: nodes[nodePosition, Self.nodePort])
    guard let chainPosition = keyPosition(family: family, port: port) else { preconditionFailure() }
    let previous = nodes[nodePosition, Self.previousWord(family)]
    let next = nodes[nodePosition, Self.nextWord(family)]
    if previous != 0 {
      guard let previousPosition = nodes.position(of: previous) else { preconditionFailure() }
      nodes[previousPosition, Self.nextWord(family)] = next
    } else {
      keys[chainPosition, Self.keyHead] = next
    }
    if next != 0 {
      guard let nextPosition = nodes.position(of: next) else { preconditionFailure() }
      nodes[nextPosition, Self.previousWord(family)] = previous
    } else {
      keys[chainPosition, Self.keyTail] = previous
    }
    if previous == 0 && next == 0 {
      _ = keys.remove(Self.demuxKey(family: family, port: port))
    }
  }

  /// Append `id` to every chain in `families`, which is a mask of `v4Mask`
  /// and `v6Mask`. Reinserting a live id is idempotent only when it names
  /// the same port and families; rebinding must be expressed as removal
  /// followed by insertion. False, changing nothing, means fixed mailbox or
  /// exact-key memory is full and `id` was absent.
  @discardableResult
  public func append(_ id: UInt64, port: UInt16, families: UInt64) -> Bool {
    guard id != 0, families != 0, families & ~(Self.v4Mask | Self.v6Mask) == 0 else { return false }
    if let existing = nodes.position(of: id) {
      return UInt16(truncatingIfNeeded: nodes[existing, Self.nodePort]) == port
        && nodes[existing, Self.nodeFamilies] == families
    }
    guard let nodePosition = nodes.insert(id) else { return false }
    nodes[nodePosition, Self.nodePort] = UInt64(port)
    nodes[nodePosition, Self.nodeFamilies] = families
    nodes[nodePosition, Self.nodePreviousV4] = 0
    nodes[nodePosition, Self.nodeNextV4] = 0
    nodes[nodePosition, Self.nodePreviousV6] = 0
    nodes[nodePosition, Self.nodeNextV6] = 0
    var linkedV4 = false
    if families & Self.v4Mask != 0 {
      guard link(id, port: port, family: .v4) else {
        _ = nodes.remove(id)
        return false
      }
      linkedV4 = true
    }
    if families & Self.v6Mask != 0 {
      guard link(id, port: port, family: .v6) else {
        if linkedV4 { unlink(id, family: .v4) }
        _ = nodes.remove(id)
        return false
      }
    }
    return true
  }

  /// Remove `id` from every family chain it joined in constant time through
  /// its links. False means it was absent.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool {
    guard let position = nodes.position(of: id) else { return false }
    let families = nodes[position, Self.nodeFamilies]
    if families & Self.v4Mask != 0 { unlink(id, family: .v4) }
    if families & Self.v6Mask != 0 { unlink(id, family: .v6) }
    return nodes.remove(id)
  }

  /// Move every chain into empty compatible storage, preserving koids,
  /// ports, family membership and per-key registration order exactly because
  /// both underlying exact-key images move without rehashing their values.
  /// False, changing nothing, when the destination cannot hold the live
  /// mailboxes or is not empty.
  @discardableResult
  public func move(into other: PumpDatagramChains) -> Bool {
    guard other.count == 0, other.capacity >= count, other.keys.count == 0,
      other.keys.capacity >= keys.count
    else { return false }
    guard keys.move(into: other.keys) else { return false }
    guard nodes.move(into: other.nodes) else { preconditionFailure() }
    return true
  }
}
