import TarwinNetIPv6
/// Fixed MP_JOIN receiver-token correlation chains of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-162). A passive join carries
/// only the receiver token of the session it asks to join: the index walks
/// exactly the live sessions registered under that token and nothing else,
/// however many unrelated sessions the pump holds. Token collisions retain
/// every candidate in registration order so resolution can fail closed on
/// ambiguity instead of choosing one arbitrarily. One session occupies one
/// node because its receiver token is immutable for the session's lifetime.
///
/// Session ids are nonzero object identities, so zero is the empty-link
/// sentinel inside chain values. Copies of this value name the same storage.
public struct PumpJoinTokens {
  private let nodes: WordMap
  private let tokens: WordMap

  private static let header = 1
  private static let nodeValueWords = 3
  private static let tokenValueWords = 2
  private static let nodeToken = 0
  private static let nodePrevious = 1
  private static let nodeNext = 2
  private static let tokenHead = 0
  private static let tokenTail = 1

  /// The largest simultaneous-session geometry this mechanism formats.
  /// The bound is configuration memory discipline, not a protocol limit.
  public static var capacityLimit: Int { 1 << 20 }

  /// A token chain outlives no session: every chain head names a live node,
  /// so distinct tokens never exceed simultaneous sessions and session
  /// capacity is the exact worst token population.
  private static func sectionWords(capacity: Int) -> (nodes: Int, tokens: Int, total: Int)? {
    guard capacity > 0, capacity <= capacityLimit,
      let nodes = WordMap.storageWords(capacity: capacity, valueWords: nodeValueWords),
      let tokens = WordMap.storageWords(capacity: capacity, valueWords: tokenValueWords)
    else { return nil }
    guard nodes <= Int.max - tokens, nodes + tokens <= Int.max - header else { return nil }
    return (nodes, tokens, header + nodes + tokens)
  }

  /// Words needed for at most `capacity` simultaneous multipath sessions.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// Format `storage` as empty join-token chains. Nil when the memory
  /// cannot hold the measured image or capacity is outside the
  /// configuration bound.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    storage[0] = UInt64(capacity)
    let nodeStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header), count: sections.nodes)
    let tokenStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.tokens)
    guard
      let nodes = WordMap(
        formatting: nodeStorage, capacity: capacity, valueWords: Self.nodeValueWords),
      let tokens = WordMap(
        formatting: tokenStorage, capacity: capacity, valueWords: Self.tokenValueWords)
    else { return nil }
    self.nodes = nodes
    self.tokens = tokens
  }

  /// Attach storage already formatted as join-token chains. Nil when its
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
    let tokenStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: Self.header + sections.nodes), count: sections.tokens)
    guard let nodes = WordMap(attaching: nodeStorage), nodes.valueWords == Self.nodeValueWords,
      let tokens = WordMap(attaching: tokenStorage), tokens.valueWords == Self.tokenValueWords
    else { return nil }
    self.nodes = nodes
    self.tokens = tokens
  }

  public var count: Int { nodes.count }
  public var capacity: Int { nodes.capacity }
  /// How many distinct receiver tokens currently have a session chain.
  public var chainedTokenCount: Int { tokens.count }

  /// Whether one more distinct session id can be admitted. Correct pump
  /// geometry checks session admission before registration, so this is an
  /// explicit memory proof rather than a dynamic growth decision.
  public func canInsert(_ id: UInt64) -> Bool {
    nodes.contains(id) || nodes.count < nodes.capacity
  }

  /// Whether `id` is registered.
  public func contains(_ id: UInt64) -> Bool { nodes.contains(id) }

  /// The receiver token `id` registered under, or nil when it is absent.
  public func token(of id: UInt64) -> UInt32? {
    guard let position = nodes.position(of: id) else { return nil }
    return UInt32(truncatingIfNeeded: nodes[position, Self.nodeToken])
  }

  /// Register `id` at the tail of its receiver token's chain, preserving
  /// registration order among colliding candidates. False, changing nothing,
  /// when `id` is already registered, when `id` is zero, or when a new
  /// session or a new chain exceeds the formatted geometry.
  @discardableResult
  public func insert(_ id: UInt64, token: UInt32) -> Bool {
    guard id != 0, !nodes.contains(id) else { return false }
    // Invariant: chains are never empty, so tokens.count <= nodes.count; a
    // free node slot implies a free token slot for a chain that needs one.
    let key = UInt64(token)
    var createdToken = false
    let chain: Int
    if let existing = tokens.position(of: key) {
      chain = existing
    } else {
      guard let fresh = tokens.insert(key) else { return false }
      chain = fresh
      createdToken = true
    }
    guard let nodePosition = nodes.insert(id) else {
      if createdToken { _ = tokens.remove(key) }
      return false
    }
    nodes[nodePosition, Self.nodeToken] = key
    nodes[nodePosition, Self.nodePrevious] = tokens[chain, Self.tokenTail]
    nodes[nodePosition, Self.nodeNext] = 0
    let tail = tokens[chain, Self.tokenTail]
    if tail == 0 {
      tokens[chain, Self.tokenHead] = id
    } else if let tailPosition = nodes.position(of: tail) {
      nodes[tailPosition, Self.nodeNext] = id
    }
    tokens[chain, Self.tokenTail] = id
    return true
  }

  /// Unlink `id` from its token chain. False when it was never registered.
  /// The token entry dies with its last session so distinct tokens never
  /// exceed live sessions.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool {
    guard let position = nodes.position(of: id) else { return false }
    let token = nodes[position, Self.nodeToken]
    let previous = nodes[position, Self.nodePrevious]
    let next = nodes[position, Self.nodeNext]
    if let chain = tokens.position(of: token) {
      if previous == 0 {
        tokens[chain, Self.tokenHead] = next
      } else if let previousPosition = nodes.position(of: previous) {
        nodes[previousPosition, Self.nodeNext] = next
      }
      if next == 0 {
        tokens[chain, Self.tokenTail] = previous
      } else if let nextPosition = nodes.position(of: next) {
        nodes[nextPosition, Self.nodePrevious] = previous
      }
      if tokens[chain, Self.tokenHead] == 0 { _ = tokens.remove(token) }
    }
    return nodes.remove(id)
  }

  /// Visit the session ids registered under the exact receiver token, in
  /// registration order. Sessions of unrelated tokens never enter the
  /// traversal. The closure runs synchronously and must not mutate the
  /// table it is visiting.
  public func forEach(token: UInt32, _ body: (UInt64) -> Void) {
    guard let chain = tokens.position(of: UInt64(token)) else { return }
    var current = tokens[chain, Self.tokenHead]
    while current != 0 {
      guard let position = nodes.position(of: current) else { return }
      let next = nodes[position, Self.nodeNext]
      body(current)
      current = next
    }
  }

  /// The first session id registered under the exact receiver token, or
  /// nil when no live session carries it.
  public func first(token: UInt32) -> UInt64? {
    guard let chain = tokens.position(of: UInt64(token)) else { return nil }
    let first = tokens[chain, Self.tokenHead]
    return first == 0 ? nil : first
  }

  /// Drop every session. The table keeps its capacity and storage.
  public func removeAll() {
    nodes.removeAll()
    tokens.removeAll()
  }
}
