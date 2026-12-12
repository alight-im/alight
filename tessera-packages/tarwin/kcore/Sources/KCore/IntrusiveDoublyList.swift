/// A link embedded in a caller-owned record for a doubly linked intrusive list.
/// -2 is detached; -1 is the list boundary. Indices are relative to the fixed
/// node pool supplied to the list, never global object identities.
public struct IntrusiveDoublyLink {
  fileprivate var next = -2
  fileprivate var previous = -2
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveDoublyNode {
  @_semantics("tarwin.context.any")
  var doublyLink: IntrusiveDoublyLink { get set }
}

/// A doubly linked intrusive list over pinned caller-owned storage. All
/// insertion, removal and pop operations are O(1) and never allocate. The
/// caller serializes access and must not mutate links outside this value.
@safe
public struct IntrusiveDoublyList<Node: IntrusiveDoublyNode>: ~Copyable {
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

  /// Pin and exclusively serialize the node pool for the list's lifetime.
  /// Construction rejects an already linked node instead of stealing it from
  /// another list and corrupting both ownership domains.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are initialized, pinned for the collection's lifetime and used by
  // nothing else; here they are read and written only over their own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for unsafe node in unsafe nodes
    where node.doublyLink.next != -2 || node.doublyLink.previous != -2 {
      return nil
    }
    unsafe self.nodes = unsafe nodes
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private func detached(_ index: Int) -> Bool {
    unsafe nodes.indices.contains(index) && nodes[index].doublyLink.next == -2
      && nodes[index].doublyLink.previous == -2
  }

  /// Whether this pool index is currently attached to the list. Pool
  /// exclusion is the ownership invariant: any attached link in this pinned
  /// pool belongs to this list, so the attached mark itself is exact and this
  /// membership query never scans the chain.
  // Invariant: `nodes` is the pool the initializer's caller pinned for this
  // collection's lifetime and gave it exclusive use of, links included. The
  // index argument is range-checked before the pool is read and the negative
  // detached sentinel is tested as data, never used as an index.
  @_semantics("tarwin.context.any")
  public func contains(_ index: Int) -> Bool {
    unsafe nodes.indices.contains(index) && nodes[index].doublyLink.next != -2
      && nodes[index].doublyLink.previous != -2
  }

  /// The node after a live anchor, or nil at the tail, for a detached or
  /// foreign anchor. Because membership is the exact attached mark under pool
  /// exclusion, this is one membership check and one link load in constant
  /// time; it never scans the list.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func next(after index: Int) -> Int? {
    guard contains(index) else { return nil }
    let next = unsafe nodes[index].doublyLink.next
    return next == -1 ? nil : next
  }

  /// The node before a live anchor, or nil at the head, for a detached or
  /// foreign anchor. This is the reverse constant-time neighbour lookup and
  /// never scans the list.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func previous(before index: Int) -> Int? {
    guard contains(index) else { return nil }
    let previous = unsafe nodes[index].doublyLink.previous
    return previous == -1 ? nil : previous
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func prepend(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    unsafe nodes[index].doublyLink.previous = -1
    unsafe nodes[index].doublyLink.next = head
    if head != -1 { unsafe nodes[head].doublyLink.previous = index } else { tail = index }
    head = index
    count += 1
    return true
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func append(_ index: Int) -> Bool {
    guard detached(index) else { return false }
    unsafe nodes[index].doublyLink.previous = tail
    unsafe nodes[index].doublyLink.next = -1
    if tail != -1 { unsafe nodes[tail].doublyLink.next = index } else { head = index }
    tail = index
    count += 1
    return true
  }

  /// Insert one detached node immediately after an attached node in O(1).
  /// Pool exclusion is the ownership invariant: an attached link in this
  /// pinned pool belongs to this list, so no scan is needed to prove the
  /// anchor's membership. False changes neither node nor list.
  // Invariant: `nodes` is the pinned exclusive pool of the initializer
  // contract. Both indices are range-checked before use; an attached anchor's
  // neighbours were range-checked when attached and boundary sentinels are
  // tested before use as indices.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int, after anchor: Int) -> Bool {
    guard detached(index), unsafe nodes.indices.contains(anchor),
      unsafe nodes[anchor].doublyLink.next != -2,
      unsafe nodes[anchor].doublyLink.previous != -2
    else { return false }
    let next = unsafe nodes[anchor].doublyLink.next
    unsafe nodes[index].doublyLink.previous = anchor
    unsafe nodes[index].doublyLink.next = next
    unsafe nodes[anchor].doublyLink.next = index
    if next == -1 {
      tail = index
    } else {
      unsafe nodes[next].doublyLink.previous = index
    }
    count += 1
    return true
  }

  /// Insert one detached node immediately before an attached node in O(1),
  /// with the same exact ownership rule as insertion after an anchor.
  // Invariant: `nodes` is the pinned exclusive pool of the initializer
  // contract. Both indices are range-checked before use; an attached anchor's
  // neighbours were range-checked when attached and boundary sentinels are
  // tested before use as indices.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int, before anchor: Int) -> Bool {
    guard detached(index), unsafe nodes.indices.contains(anchor),
      unsafe nodes[anchor].doublyLink.next != -2,
      unsafe nodes[anchor].doublyLink.previous != -2
    else { return false }
    let previous = unsafe nodes[anchor].doublyLink.previous
    unsafe nodes[index].doublyLink.previous = previous
    unsafe nodes[index].doublyLink.next = anchor
    unsafe nodes[anchor].doublyLink.previous = index
    if previous == -1 {
      head = index
    } else {
      unsafe nodes[previous].doublyLink.next = index
    }
    count += 1
    return true
  }

  /// Move an attached node to the head in O(1), preserving the order of the
  /// other nodes. A node already at the head is exact success and unchanged.
  // Invariant: removal detaches only a node this list owns and prepend then
  // reuses that same initialized pool index; no foreign storage is formed.
  @_semantics("tarwin.context.any")
  public mutating func moveToFront(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].doublyLink.next != -2,
      unsafe nodes[index].doublyLink.previous != -2
    else { return false }
    if head == index { return true }
    guard remove(index) else { return false }
    return prepend(index)
  }

  /// Move an attached node to the tail in O(1), preserving the order of the
  /// other nodes. A node already at the tail is exact success and unchanged.
  // Invariant: removal detaches only a node this list owns and append then
  // reuses that same initialized pool index; no foreign storage is formed.
  @_semantics("tarwin.context.any")
  public mutating func moveToBack(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].doublyLink.next != -2,
      unsafe nodes[index].doublyLink.previous != -2
    else { return false }
    if tail == index { return true }
    guard remove(index) else { return false }
    return append(index)
  }

  /// Remove an attached node by pool index in O(1). False means the index is
  /// foreign, detached or outside the pinned pool and nothing changed.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ index: Int) -> Bool {
    // Pool exclusion is the ownership invariant: any attached link in this
    // pinned pool belongs to this list, so removal itself stays O(1).
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].doublyLink.next != -2,
      unsafe nodes[index].doublyLink.previous != -2
    else { return false }
    let previous = unsafe nodes[index].doublyLink.previous
    let next = unsafe nodes[index].doublyLink.next
    if previous == -1 { head = next } else { unsafe nodes[previous].doublyLink.next = next }
    if next == -1 { tail = previous } else { unsafe nodes[next].doublyLink.previous = previous }
    unsafe nodes[index].doublyLink = IntrusiveDoublyLink()
    count -= 1
    if count == 0 {
      head = -1
      tail = -1
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func popFirst() -> Int? {
    guard let index = first else { return nil }
    return remove(index) ? index : nil
  }

  @_semantics("tarwin.context.any")
  public mutating func popLast() -> Int? {
    guard let index = last else { return nil }
    return remove(index) ? index : nil
  }

  /// Detach every node and return the list to empty. This is linear in the
  /// fixed pool capacity and is intended for controlled teardown or reuse of
  /// the whole pool, not ordinary removal-heavy operation. Unlike
  /// `drain(into:)`, it transfers no membership evidence; it remains the
  /// whole-pool formatting operation when spare slots may also need their
  /// links rewritten.
  // Invariant: `nodes` is the pool the initializer's caller pinned for this
  // collection's lifetime and gave it exclusive use of, links included; every
  // write below is indexed by the pinned pool's own indices.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    for index in unsafe nodes.indices {
      unsafe nodes[index].doublyLink = IntrusiveDoublyLink()
    }
    head = -1
    tail = -1
    count = 0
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
      let next = unsafe nodes[index].doublyLink.next
      unsafe nodes[index].doublyLink = IntrusiveDoublyLink()
      unsafe output[written] = index
      written += 1
      current = next
    }
    return written
  }

  /// Diagnostic invariant check for tests and debug kernels. The scan is
  /// bounded by the pool size, so a corrupt cycle cannot make validation spin.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    if count == 0 { return head == -1 && tail == -1 }
    guard head != -1, tail != -1, unsafe nodes.indices.contains(head),
      unsafe nodes.indices.contains(tail),
      unsafe nodes[head].doublyLink.previous == -1, unsafe nodes[tail].doublyLink.next == -1
    else { return false }
    var seen = 0
    var previous = -1
    var cursor = head
    while cursor != -1 {
      guard unsafe nodes.indices.contains(cursor), seen < count else { return false }
      guard unsafe nodes[cursor].doublyLink.previous == previous else { return false }
      previous = cursor
      cursor = unsafe nodes[cursor].doublyLink.next
      seen += 1
    }
    return seen == count && previous == tail
  }
}
