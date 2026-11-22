/// A link embedded in a caller-owned record. -2 is detached; -1 ends a list.
public struct IntrusiveLink {
  fileprivate var next = -2
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveNode {
  @_semantics("tarwin.context.any")
  var listLink: IntrusiveLink { get set }
}

/// A singly linked list over a fixed pool. Indices are relative to this
/// pool, not stable handles. Push and pop never allocate or traverse.
@safe
public struct IntrusiveList<Node: IntrusiveNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private var head = -1
  @_semantics("tarwin.context.any")
  public var first: Int? { head == -1 ? nil : head }

  /// Pin and exclusively serialize the nodes for the list's lifetime.
  /// Only this list may change the links; drain it before reusing them.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are initialized, pinned for the collection's lifetime and used by
  // nothing else; here they are read and written only over their own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for unsafe node in unsafe nodes where node.listLink.next != -2 { return nil }
    unsafe self.nodes = unsafe nodes
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func prepend(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].listLink.next == -2 else {
      return false
    }
    unsafe nodes[index].listLink.next = head
    head = index
    return true
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func popFirst() -> Int? {
    guard let index = first else { return nil }
    head = unsafe nodes[index].listLink.next
    unsafe nodes[index].listLink = IntrusiveLink()
    return index
  }
}
