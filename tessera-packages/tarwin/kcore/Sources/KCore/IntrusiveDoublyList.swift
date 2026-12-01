/// A link embedded in a caller-owned record for a doubly linked intrusive list.
/// -2 is detached; -1 is the list boundary. Indices are relative to the fixed
/// node pool supplied to the list, never global object identities.
public struct IntrusiveDoublyLink {
  fileprivate var next = -2
  fileprivate var previous = -2
  public init() {}
}

public protocol IntrusiveDoublyNode {
  var doublyLink: IntrusiveDoublyLink { get set }
}

/// A doubly linked intrusive list over pinned caller-owned storage. All
/// insertion, removal and pop operations are O(1) and never allocate. The
/// caller serializes access and must not mutate links outside this value.
public struct IntrusiveDoublyList<Node: IntrusiveDoublyNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private var head = -1
  private var tail = -1
  public private(set) var count = 0

  public var first: Int? { head == -1 ? nil : head }
  public var last: Int? { tail == -1 ? nil : tail }
  public var isEmpty: Bool { count == 0 }

  /// Pin and exclusively serialize the node pool for the list's lifetime.
  /// Construction rejects an already linked node instead of stealing it from
  /// another list and corrupting both ownership domains.
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for node in nodes where node.doublyLink.next != -2 || node.doublyLink.previous != -2 {
      return nil
    }
    self.nodes = nodes
  }

  private func detached(_ index: Int) -> Bool {
    nodes.indices.contains(index) && nodes[index].doublyLink.next == -2
      && nodes[index].doublyLink.previous == -2
  }

  public func contains(_ index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].doublyLink.next != -2 else { return false }
    var cursor = head
    var steps = 0
    while cursor != -1 && steps <= count {
      if cursor == index { return true }
      cursor = nodes[cursor].doublyLink.next
      steps += 1
    }
    return false
  }

  public func next(after index: Int) -> Int? {
    guard contains(index) else { return nil }
    let next = nodes[index].doublyLink.next
    return next == -1 ? nil : next
  }

  public func previous(before index: Int) -> Int? {
    guard contains(index) else { return nil }
    let previous = nodes[index].doublyLink.previous
    return previous == -1 ? nil : previous
  }

  public mutating func prepend(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    nodes[index].doublyLink.previous = -1
    nodes[index].doublyLink.next = head
    if head != -1 { nodes[head].doublyLink.previous = index } else { tail = index }
    head = index
    count += 1
    return true
  }

  public mutating func append(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    nodes[index].doublyLink.previous = tail
    nodes[index].doublyLink.next = -1
    if tail != -1 { nodes[tail].doublyLink.next = index } else { head = index }
    tail = index
    count += 1
    return true
  }

  /// Remove an attached node by pool index in O(1). False means the index is
  /// foreign, detached or outside the pinned pool and nothing changed.
  public mutating func remove(_ index: Int) -> Bool {
    // Pool exclusion is the ownership invariant: any attached link in this
    // pinned pool belongs to this list, so removal itself stays O(1).
    guard nodes.indices.contains(index), nodes[index].doublyLink.next != -2,
      nodes[index].doublyLink.previous != -2
    else { return false }
    let previous = nodes[index].doublyLink.previous
    let next = nodes[index].doublyLink.next
    if previous == -1 { head = next } else { nodes[previous].doublyLink.next = next }
    if next == -1 { tail = previous } else { nodes[next].doublyLink.previous = previous }
    nodes[index].doublyLink = IntrusiveDoublyLink()
    count -= 1
    if count == 0 {
      head = -1
      tail = -1
    }
    return true
  }

  public mutating func popFirst() -> Int? {
    guard let index = first else { return nil }
    return remove(index) ? index : nil
  }

  public mutating func popLast() -> Int? {
    guard let index = last else { return nil }
    return remove(index) ? index : nil
  }

  /// Diagnostic invariant check for tests and debug kernels. The scan is
  /// bounded by the pool size, so a corrupt cycle cannot make validation spin.
  public func validate() -> Bool {
    if count == 0 { return head == -1 && tail == -1 }
    guard head != -1, tail != -1, nodes.indices.contains(head), nodes.indices.contains(tail),
      nodes[head].doublyLink.previous == -1, nodes[tail].doublyLink.next == -1
    else { return false }
    var seen = 0
    var previous = -1
    var cursor = head
    while cursor != -1 {
      guard nodes.indices.contains(cursor), seen < count else { return false }
      guard nodes[cursor].doublyLink.previous == previous else { return false }
      previous = cursor
      cursor = nodes[cursor].doublyLink.next
      seen += 1
    }
    return seen == count && previous == tail
  }
}
