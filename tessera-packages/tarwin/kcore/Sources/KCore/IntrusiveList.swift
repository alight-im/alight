/// A link embedded in a caller-owned record for one singly linked intrusive
/// list. -2 is detached; -1 is the list boundary. Indices are relative to the
/// fixed node pool supplied to the list, never global object identities.
public struct IntrusiveLink {
  fileprivate var next = -2
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveNode {
  @_semantics("tarwin.context.any")
  var listLink: IntrusiveLink { get set }
}

/// A singly linked intrusive list over pinned caller-owned storage.
///
/// Endpoint insertion and removal, insertion after a live anchor, removal of
/// the node after a live anchor, neighbour lookup and first-to-back rotation
/// are O(1); none allocates or scans. Singly linked ownership cannot remove
/// an arbitrary node in constant time because the node's predecessor is not
/// represented in its link. `removeByScanning` is therefore named for its
/// explicit O(count) predecessor search; callers that need constant-time
/// arbitrary removal use `IntrusiveDoublyList` instead.
///
/// Pool exclusion is the ownership invariant: any attached link in this
/// pinned pool belongs to this list. The caller serializes access and must
/// not mutate links outside this value. Dropping or reusing the pool while a
/// node is attached is a composition bug, exactly as with the other fixed
/// intrusive collections.
@safe
public struct IntrusiveList<Node: IntrusiveNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private var head = -1
  private var tail = -1
  public private(set) var count = 0

  @_semantics("tarwin.context.any")
  public var first: Int? { head == -1 ? nil : head }
  @_semantics("tarwin.context.any")
  public var last: Int? { tail == -1 ? nil : tail }
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }

  /// Pin and exclusively serialize the nodes for the list's lifetime.
  /// Construction refuses an already linked node instead of stealing it from
  /// another list owner and corrupting both ownership domains.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffer is initialized, pinned for the collection's lifetime and used by
  // nothing else; here it is read only over its own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for unsafe node in unsafe nodes where node.listLink.next != -2 { return nil }
    unsafe self.nodes = unsafe nodes
  }

  // Invariant: `nodes` is the pool the initializer's caller pinned for this
  // collection's lifetime and gave it exclusive use of, links included. An
  // index argument is range-checked before the pool is read; an index read
  // from a link or endpoint was range-checked when its node was attached,
  // and the negative detached and end sentinels are tested before any use as
  // an index.
  @_semantics("tarwin.context.any")
  private func attached(_ index: Int) -> Bool {
    unsafe nodes.indices.contains(index) && nodes[index].listLink.next != -2
  }

  // Invariant: as for `attached`; this only reads the already checked pool.
  @_semantics("tarwin.context.any")
  private func detached(_ index: Int) -> Bool {
    unsafe nodes.indices.contains(index) && nodes[index].listLink.next == -2
  }

  /// Whether this pool index is currently attached to the list. Because the
  /// pool belongs to one list owner, the attached mark itself is exact and
  /// this is not a scan.
  // Invariant: as for `attached`; this only reads the already checked pool.
  @_semantics("tarwin.context.any")
  public func contains(_ index: Int) -> Bool {
    attached(index)
  }

  /// The node after a live anchor, or nil at the tail, for a detached or
  /// foreign anchor. This is one link load and never scans the list.
  // Invariant: as for `attached`; the end sentinel is tested before the
  // result is returned as an index.
  @_semantics("tarwin.context.any")
  public func next(after anchor: Int) -> Int? {
    guard attached(anchor) else { return nil }
    let next = unsafe nodes[anchor].listLink.next
    return next == -1 ? nil : next
  }

  /// Prepend one detached node at the head in O(1). False means the index is
  /// outside the pool or already linked and leaves the list unchanged.
  // Invariant: as for `attached`; the endpoint and link writes below touch
  // only nodes admitted by the range and detached checks.
  @_semantics("tarwin.context.any")
  public mutating func prepend(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    unsafe nodes[index].listLink.next = head
    head = index
    if tail == -1 { tail = index }
    count += 1
    return true
  }

  /// Append one detached node at the tail in O(1), preserving FIFO endpoint
  /// order without walking the chain. False means the index is outside the
  /// pool or already linked and leaves the list unchanged.
  // Invariant: as for `attached`; `tail` is either -1 in an empty list or an
  // attached node of this list, so the link write through it is inside the
  // pinned pool.
  @_semantics("tarwin.context.any")
  public mutating func append(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    unsafe nodes[index].listLink.next = -1
    if tail == -1 {
      head = index
    } else {
      unsafe nodes[tail].listLink.next = index
    }
    tail = index
    count += 1
    return true
  }

  /// Insert one detached node immediately after a live anchor in O(1).
  /// Inserting after the tail is exactly `append`. False means the new index
  /// is invalid or linked, or the anchor is foreign/detached; nothing changes.
  // Invariant: as for `attached`; both indices are checked before their links
  // are read or written and remain inside the pinned pool.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int, after anchor: Int) -> Bool {
    guard detached(index), attached(anchor), index != anchor else { return false }
    unsafe nodes[index].listLink.next = nodes[anchor].listLink.next
    unsafe nodes[anchor].listLink.next = index
    if tail == anchor { tail = index }
    count += 1
    return true
  }

  /// Remove and detach the node immediately after a live anchor in O(1),
  /// returning its pool index. Nil means the anchor is foreign/detached or is
  /// the tail. Use `popFirst` to remove the head; a singly linked list has no
  /// predecessor link through which the head can be removed "after" another
  /// node.
  // Invariant: as for `attached`; the candidate read from an attached link
  // is either the end sentinel or an index admitted when it was attached.
  @_semantics("tarwin.context.any")
  public mutating func removeAfter(_ anchor: Int) -> Int? {
    guard attached(anchor) else { return nil }
    let index = unsafe nodes[anchor].listLink.next
    guard index != -1 else { return nil }
    unsafe nodes[anchor].listLink.next = nodes[index].listLink.next
    if tail == index { tail = anchor }
    unsafe nodes[index].listLink = IntrusiveLink()
    count -= 1
    return index
  }

  /// Remove and detach the head in O(1).
  // Invariant: as for `attached`; `head` is either -1 in an empty list or an
  // attached node of this list.
  @_semantics("tarwin.context.any")
  public mutating func popFirst() -> Int? {
    guard let index = first else { return nil }
    head = unsafe nodes[index].listLink.next
    if tail == index {
      tail = -1
      head = -1
    }
    unsafe nodes[index].listLink = IntrusiveLink()
    count -= 1
    return index
  }

  /// Move the head to the tail in O(1), preserving the order of every other
  /// node. This is the round-robin queue primitive: the old second node
  /// becomes the head and the rotated node becomes the only tail successor
  /// boundary. False means the list does not have at least two nodes.
  // Invariant: as for `popFirst` and `append`; the operation rewrites links
  // only among nodes already admitted to this one pinned pool.
  @_semantics("tarwin.context.any")
  public mutating func moveFirstToBack() -> Bool {
    guard count > 1, head != -1, tail != -1 else { return false }
    let index = head
    head = unsafe nodes[index].listLink.next
    unsafe nodes[tail].listLink.next = index
    unsafe nodes[index].listLink.next = -1
    tail = index
    return true
  }

  /// Remove one attached node by scanning for its predecessor. This operation
  /// is deliberately named for its O(count) cost: it exists for teardown,
  /// diagnostics and rare migration from a singly linked owner, not for hot
  /// scheduling or reclamation paths. Constant-time removal remains available
  /// as `popFirst` or `removeAfter` when the caller already owns the exact
  /// predecessor anchor; constant-time arbitrary removal requires the doubly
  /// linked representation.
  ///
  /// The scan is bounded by `count`, so even a corrupted cycle cannot make
  /// the operation unbounded. False leaves the list unchanged.
  // Invariant: as for `attached`; every cursor read from a link was admitted
  // when its node was attached, the end sentinel is tested before use, and
  // removal itself goes through the checked endpoint or anchor operation.
  @_semantics("tarwin.context.any")
  public mutating func removeByScanning(_ index: Int) -> Bool {
    guard attached(index) else { return false }
    if head == index { return popFirst() == index }
    var cursor = head
    var steps = 0
    while cursor != -1, steps < count {
      let next = unsafe nodes[cursor].listLink.next
      if next == index { return removeAfter(cursor) == index }
      cursor = next
      steps += 1
    }
    return false
  }

  /// Detach every live node into caller-owned output in exact head-to-tail
  /// list order. `nil` means the output cannot hold the live population; in
  /// that case the list is left completely unchanged. Otherwise every
  /// returned index names a node whose link is detached before `drain`
  /// returns, so controlled teardown can destroy or reuse exactly the nodes
  /// that had been linked without scanning detached pool slots.
  ///
  /// The output buffer is borrowed for the duration of the call and nothing
  /// retains it. Elements past the returned count are not written. The scan
  /// follows the live chain and is linear in the drained population rather
  /// than in unrelated spare pool capacity. It is intended for controlled
  /// teardown or migration, not for ordinary removal-heavy operation.
  // Invariant: The caller of this `@unsafe` method vouches that `output`
  // names initialized, exclusive storage for the duration of the call. The
  // capacity check happens before any mutation, `written` never exceeds the
  // live population captured before teardown, and the output write is
  // therefore inside the buffer. Chain indices were range-checked when their
  // nodes were attached; `next` is copied before its node's link is reset,
  // and node writes stay inside the pinned pool admitted by the initializer.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    into output: UnsafeMutableBufferPointer<Int>
  ) -> Int? {
    guard output.count >= count else { return nil }
    let live = count
    var written = 0
    var current = head
    head = -1
    tail = -1
    count = 0
    while current != -1, written < live {
      let index = current
      let next = unsafe nodes[index].listLink.next
      unsafe nodes[index].listLink = IntrusiveLink()
      unsafe output[written] = index
      written += 1
      current = next
    }
    return written
  }

  /// Detach every node and return the list to empty. This is linear in the
  /// fixed pool capacity and is intended for controlled teardown or reuse of
  /// the whole pool, not ordinary removal-heavy operation. Unlike
  /// `drain(into:)`, it transfers no membership evidence; it remains the
  /// whole-pool formatting operation when spare slots may also need their
  /// links rewritten.
  // Invariant: as for `attached`; every write below is indexed by the pinned
  // pool's own indices.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    for index in unsafe nodes.indices {
      unsafe nodes[index].listLink = IntrusiveLink()
    }
    head = -1
    tail = -1
    count = 0
  }

  /// Diagnostic invariant check for tests and debug kernels. Validation is
  /// explicitly O(capacity): it walks at most `count` successors, checks exact
  /// endpoint and population agreement, then counts attached pool nodes. A
  /// functional successor chain that reaches the end sentinel in exactly
  /// `count` nodes cannot contain a duplicate: a repeated node would close a
  /// cycle and the walk could not have reached the sentinel. Equality with
  /// the pool's attached population therefore proves every attached node is
  /// reached from the head. Validation allocates nothing, mutates nothing and
  /// is not part of any hot operation.
  // Invariant: as for `attached`; link-derived indices are tested against the
  // pool before use, endpoint sentinels are never used as indices, and the
  // successor walk is bounded by `count` so corruption cannot make it cyclic.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    guard count >= 0, unsafe count <= nodes.count else { return false }
    if count == 0 { return head == -1 && tail == -1 }
    guard head != -1, tail != -1, unsafe nodes.indices.contains(head),
      unsafe nodes.indices.contains(tail)
    else { return false }

    var cursor = head
    var steps = 0
    var seenTail = false
    while cursor != -1, steps < count {
      guard unsafe nodes.indices.contains(cursor) else { return false }
      if cursor == tail {
        if seenTail { return false }
        seenTail = true
      }
      cursor = unsafe nodes[cursor].listLink.next
      steps += 1
    }
    guard cursor == -1, steps == count, seenTail,
      unsafe nodes[tail].listLink.next == -1
    else { return false }

    var attachedCount = 0
    for index in unsafe nodes.indices where unsafe nodes[index].listLink.next != -2 {
      attachedCount += 1
    }
    return attachedCount == count
  }
}
