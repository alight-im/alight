import TarwinNetIPv6
/// Fixed listener demultiplexing chains of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-142). A listener takes only
/// segments sent to its local port, so input must walk the registration-order
/// chain of that port and nothing else. This mechanism keeps one exact-key
/// index of chain nodes and one exact-key index of port heads and tails in
/// owner-supplied words. It replaces four dictionaries whose storage grew
/// outside the kernel composition's memory geometry while preserving the
/// same intrusive-chain semantics: insertion is tail append, removal follows
/// the node's links, and traversal never visits listeners on unrelated ports.
///
/// Listener ids use the pump's high-bit namespace, so zero never names a
/// listener and can be the empty link sentinel inside chain values.

/// The fixed listener-chain image. `capacity` is the number of simultaneous
/// listeners the composition admits, not the number of listener ids ever
/// minted: removal frees its node independent of the numeric id value.
public struct PumpListenerChains {
  private let nodes: WordMap
  private let ports: WordMap

  private static let header = 1
  private static let nodeValueWords = 3
  private static let portValueWords = 2
  private static let nodePrevious = 0
  private static let nodeNext = 1
  private static let nodePort = 2
  private static let portHead = 0
  private static let portTail = 1

  /// The largest simultaneous-listener geometry this mechanism formats.
  /// The bound is configuration memory discipline, not a protocol limit.
  public static var capacityLimit: Int { 1 << 20 }

  private static func portCapacity(listenerCapacity: Int) -> Int {
    min(listenerCapacity, 65_536)
  }

  private static func sectionWords(capacity: Int) -> (nodes: Int, ports: Int, total: Int)? {
    guard capacity > 0, capacity <= capacityLimit,
      let nodes = WordMap.storageWords(capacity: capacity, valueWords: nodeValueWords),
      let ports = WordMap.storageWords(
        capacity: portCapacity(listenerCapacity: capacity), valueWords: portValueWords)
    else { return nil }
    guard nodes <= Int.max - ports, nodes + ports <= Int.max - header else { return nil }
    return (nodes, ports, header + nodes + ports)
  }

  /// Words needed for at most `capacity` simultaneous listeners.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// Format `storage` as empty listener chains. Nil when the memory cannot
  /// hold the measured image or capacity is outside the configuration bound.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    storage[0] = UInt64(capacity)
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    let portStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.ports)
    guard let nodes = WordMap(
      formatting: nodeStorage, capacity: capacity, valueWords: Self.nodeValueWords),
      let ports = WordMap(
        formatting: portStorage, capacity: Self.portCapacity(listenerCapacity: capacity),
        valueWords: Self.portValueWords)
    else { return nil }
    self.nodes = nodes
    self.ports = ports
  }

  /// Attach storage already formatted as listener chains. Nil when its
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
    let portStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.ports)
    guard let nodes = WordMap(attaching: nodeStorage), nodes.valueWords == Self.nodeValueWords,
      let ports = WordMap(attaching: portStorage), ports.valueWords == Self.portValueWords
    else { return nil }
    self.nodes = nodes
    self.ports = ports
  }

  public var count: Int { nodes.count }
  public var capacity: Int { nodes.capacity }
  /// How many ports currently have a listener chain.
  public var chainedPortCount: Int { ports.count }

  private func portPosition(_ port: UInt16) -> Int? {
    ports.position(of: UInt64(port))
  }

  private func portValue(_ position: Int, _ word: Int) -> UInt64 {
    ports[position, word]
  }

  private func setPortValue(_ position: Int, _ word: Int, _ value: UInt64) {
    ports[position, word] = value
  }

  /// Whether one more distinct listener id can be admitted. Correct worker
  /// geometry checks endpoint admission before registration, so this is an
  /// explicit memory proof rather than a dynamic growth decision.
  public func canInsert(_ id: UInt64) -> Bool {
    nodes.contains(id) || nodes.count < nodes.capacity
  }

  /// The first listener registered for `port`, or nil when the port has no
  /// chain.
  public func head(forPort port: UInt16) -> UInt64? {
    guard let position = portPosition(port) else { return nil }
    let head = portValue(position, Self.portHead)
    return head == 0 ? nil : head
  }

  /// The listener after `id` in its port chain, or nil at the tail. Nil is
  /// also the answer for an unregistered id; callers normally traverse from
  /// `head` and therefore already know the node exists.
  public func next(after id: UInt64) -> UInt64? {
    guard let position = nodes.position(of: id) else { return nil }
    let next = nodes[position, Self.nodeNext]
    return next == 0 ? nil : next
  }

  /// The port one registered chain node belongs to.
  public func port(of id: UInt64) -> UInt16? {
    guard let position = nodes.position(of: id) else { return nil }
    return UInt16(truncatingIfNeeded: nodes[position, Self.nodePort])
  }

  /// Whether `id` currently occupies a chain node.
  public func contains(_ id: UInt64) -> Bool { nodes.contains(id) }

  /// Append `id` to the registration-order chain of `port`. Reinserting a
  /// live id is idempotent only when it names the same port; cross-port
  /// rebinding must be expressed as removal followed by insertion. False,
  /// changing nothing, means fixed listener memory is full and `id` was
  /// absent.
  @discardableResult
  public func append(_ id: UInt64, port: UInt16) -> Bool {
    if let existing = nodes.position(of: id) {
      return UInt16(truncatingIfNeeded: nodes[existing, Self.nodePort]) == port
    }
    guard let nodePosition = nodes.insert(id) else { return false }
    let portPosition: Int
    if let existing = self.portPosition(port) {
      portPosition = existing
    } else {
      guard let inserted = ports.insert(UInt64(port)) else {
        _ = nodes.remove(id)
        return false
      }
      portPosition = inserted
      setPortValue(portPosition, Self.portHead, 0)
      setPortValue(portPosition, Self.portTail, 0)
    }
    let tail = portValue(portPosition, Self.portTail)
    if tail != 0, let tailPosition = nodes.position(of: tail) {
      nodes[tailPosition, Self.nodeNext] = id
    }
    if portValue(portPosition, Self.portHead) == 0 {
      setPortValue(portPosition, Self.portHead, id)
    }
    setPortValue(portPosition, Self.portTail, id)
    nodes[nodePosition, Self.nodePrevious] = tail
    nodes[nodePosition, Self.nodeNext] = 0
    nodes[nodePosition, Self.nodePort] = UInt64(port)
    return true
  }

  /// Remove `id` from its port chain in constant time through its links.
  /// False means it was absent. When the chain becomes empty its port record
  /// leaves the port index as well, so churn cannot degrade later lookup.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool {
    guard let nodePosition = nodes.position(of: id) else { return false }
    let port = UInt16(truncatingIfNeeded: nodes[nodePosition, Self.nodePort])
    let previous = nodes[nodePosition, Self.nodePrevious]
    let next = nodes[nodePosition, Self.nodeNext]
    guard let chainPosition = portPosition(port) else { preconditionFailure() }
    if previous != 0 {
      guard let previousPosition = nodes.position(of: previous) else { preconditionFailure() }
      nodes[previousPosition, Self.nodeNext] = next
    } else {
      setPortValue(chainPosition, Self.portHead, next)
    }
    if next != 0 {
      guard let nextPosition = nodes.position(of: next) else { preconditionFailure() }
      nodes[nextPosition, Self.nodePrevious] = previous
    } else {
      setPortValue(chainPosition, Self.portTail, previous)
    }
    if previous == 0 && next == 0 {
      _ = ports.remove(UInt64(port))
    }
    return nodes.remove(id)
  }

  /// Move every chain into empty compatible storage, preserving ids, ports
  /// and registration order exactly because both underlying exact-key images
  /// move without rehashing their values. False, changing nothing, when the
  /// destination cannot hold the live listeners or is not empty.
  @discardableResult
  public func move(into other: PumpListenerChains) -> Bool {
    guard other.count == 0, other.capacity >= count, other.ports.count == 0,
      other.ports.capacity >= ports.count
    else { return false }
    guard ports.move(into: other.ports) else { return false }
    guard nodes.move(into: other.nodes) else { preconditionFailure() }
    return true
  }
}
