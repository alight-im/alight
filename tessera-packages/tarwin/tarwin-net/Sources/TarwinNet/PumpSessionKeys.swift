import TarwinNetIPv6
/// Fixed MP_JOIN key-pair correlation chains of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-161). A joined subflow's
/// adoption correlates its exchanged key pair with the session that pair
/// names: the index walks exactly the sessions whose local key is the
/// pair's, filtering the peer key, and nothing else — unrelated session
/// population never enters a join's traversal. One session occupies one
/// node however the join population is shaped, and the chain of one exact
/// local key preserves registration order so colliding key pairs retain
/// every candidate; resolution fails closed on ambiguity instead of
/// choosing one arbitrarily.
///
/// Session ids are nonzero object identities, so zero is the empty-link
/// sentinel inside chain values. Copies of this value name the same
/// storage.
public struct PumpSessionKeys {
  private let nodes: WordMap
  private let keys: WordMap

  private static let header = 1
  private static let nodeValueWords = 4
  private static let keyValueWords = 2
  private static let nodeLocalKey = 0
  private static let nodePeerKey = 1
  private static let nodePrevious = 2
  private static let nodeNext = 3
  private static let keyHead = 0
  private static let keyTail = 1

  /// The largest simultaneous-session geometry this mechanism formats.
  /// The bound is configuration memory discipline, not a protocol limit.
  public static var capacityLimit: Int { 1 << 20 }

  /// One key entry outlives no session: every chain head names a live
  /// node, so distinct local keys never exceed simultaneous sessions and
  /// session capacity is the exact worst key population.
  private static func sectionWords(capacity: Int) -> (nodes: Int, keys: Int, total: Int)? {
    guard capacity > 0, capacity <= capacityLimit,
      let nodes = WordMap.storageWords(capacity: capacity, valueWords: nodeValueWords),
      let keys = WordMap.storageWords(capacity: capacity, valueWords: keyValueWords)
    else { return nil }
    guard nodes <= Int.max - keys, nodes + keys <= Int.max - header else { return nil }
    return (nodes, keys, header + nodes + keys)
  }

  /// Words needed for at most `capacity` simultaneous multipath sessions.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// Format `storage` as empty session-key chains. Nil when the memory
  /// cannot hold the measured image or capacity is outside the
  /// configuration bound.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    storage[0] = UInt64(capacity)
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    let keyStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.keys)
    guard
      let nodes = WordMap(
        formatting: nodeStorage, capacity: capacity, valueWords: Self.nodeValueWords),
      let keys = WordMap(
        formatting: keyStorage, capacity: capacity, valueWords: Self.keyValueWords)
    else { return nil }
    self.nodes = nodes
    self.keys = keys
  }

  /// Attach storage already formatted as session-key chains. Nil when its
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
  /// How many distinct local keys currently have a session chain.
  public var chainedKeyCount: Int { keys.count }

  /// Whether one more distinct session id can be admitted. Correct pump
  /// geometry checks session admission before registration, so this is an
  /// explicit memory proof rather than a dynamic growth decision.
  public func canInsert(_ id: UInt64) -> Bool {
    nodes.contains(id) || nodes.count < nodes.capacity
  }

  /// Whether `id` is registered.
  public func contains(_ id: UInt64) -> Bool { nodes.contains(id) }

  /// The key pair `id` registered under, or nil when it is absent.
  public func keys(of id: UInt64) -> (localKey: UInt64, peerKey: UInt64)? {
    guard let position = nodes.position(of: id) else { return nil }
    return (nodes[position, Self.nodeLocalKey], nodes[position, Self.nodePeerKey])
  }

  /// Register `id` at the tail of its local key's chain, preserving
  /// registration order among colliding candidates. False, changing
  /// nothing, when `id` is already registered, when `id` is zero, or when
  /// a new session or a new chain exceeds the formatted geometry.
  @discardableResult
  public func insert(_ id: UInt64, localKey: UInt64, peerKey: UInt64) -> Bool {
    guard id != 0, !nodes.contains(id) else { return false }
    // Invariant: chains are never empty, so keys.count <= nodes.count; a
    // free node slot implies a free key slot for a chain that needs one.
    var createdKey = false
    let chain: Int
    if let existing = keys.position(of: localKey) {
      chain = existing
    } else {
      guard let fresh = keys.insert(localKey) else { return false }
      chain = fresh
      createdKey = true
    }
    guard let nodePosition = nodes.insert(id) else {
      if createdKey { _ = keys.remove(localKey) }
      return false
    }
    nodes[nodePosition, Self.nodeLocalKey] = localKey
    nodes[nodePosition, Self.nodePeerKey] = peerKey
    nodes[nodePosition, Self.nodePrevious] = keys[chain, Self.keyTail]
    nodes[nodePosition, Self.nodeNext] = 0
    let tail = keys[chain, Self.keyTail]
    if tail == 0 {
      keys[chain, Self.keyHead] = id
    } else if let tailPosition = nodes.position(of: tail) {
      nodes[tailPosition, Self.nodeNext] = id
    }
    keys[chain, Self.keyTail] = id
    return true
  }

  /// Unlink `id` from its chain. False when it was never registered. The
  /// key entry dies with its last session so distinct local keys never
  /// exceed live sessions.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool {
    guard let position = nodes.position(of: id) else { return false }
    let localKey = nodes[position, Self.nodeLocalKey]
    let previous = nodes[position, Self.nodePrevious]
    let next = nodes[position, Self.nodeNext]
    if let chain = keys.position(of: localKey) {
      if previous == 0 {
        keys[chain, Self.keyHead] = next
      } else if let previousPosition = nodes.position(of: previous) {
        nodes[previousPosition, Self.nodeNext] = next
      }
      if next == 0 {
        keys[chain, Self.keyTail] = previous
      } else if let nextPosition = nodes.position(of: next) {
        nodes[nextPosition, Self.nodePrevious] = previous
      }
      if keys[chain, Self.keyHead] == 0 { _ = keys.remove(localKey) }
    }
    return nodes.remove(id)
  }

  /// Visit the session ids registered under the exact key pair, in
  /// registration order. The walk follows the local key's chain and
  /// filters the peer key, so only exact collisions of the 64-bit local
  /// key cost extra steps; sessions of unrelated keys never enter the
  /// traversal. The closure runs synchronously and must not mutate the
  /// table it is visiting.
  public func forEach(localKey: UInt64, peerKey: UInt64, _ body: (UInt64) -> Void) {
    guard let chain = keys.position(of: localKey) else { return }
    var current = keys[chain, Self.keyHead]
    while current != 0 {
      guard let position = nodes.position(of: current) else { return }
      let next = nodes[position, Self.nodeNext]
      if nodes[position, Self.nodePeerKey] == peerKey { body(current) }
      current = next
    }
  }

  /// The first session id registered under the exact key pair, or nil
  /// when no live session carries it.
  public func first(localKey: UInt64, peerKey: UInt64) -> UInt64? {
    guard let chain = keys.position(of: localKey) else { return nil }
    var current = keys[chain, Self.keyHead]
    while current != 0 {
      guard let position = nodes.position(of: current) else { return nil }
      if nodes[position, Self.nodePeerKey] == peerKey { return current }
      current = nodes[position, Self.nodeNext]
    }
    return nil
  }

  /// Drop every session. The table keeps its capacity and storage.
  public func removeAll() {
    nodes.removeAll()
    keys.removeAll()
  }
}
