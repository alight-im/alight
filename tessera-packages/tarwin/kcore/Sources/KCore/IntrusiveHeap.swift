/// A link embedded in a caller-owned record for one fixed-capacity priority
/// heap. -2 is detached; otherwise the value is the node's exact position in
/// the heap's caller-owned index array. The heap owns only this link state;
/// the record and all index storage belong to the caller.
public struct IntrusiveHeapLink {
  fileprivate var position = -2
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveHeapNode {
  @_semantics("tarwin.context.any")
  var heapLink: IntrusiveHeapLink { get set }
  @_semantics("tarwin.context.any")
  var heapPriority: UInt64 { get }
}

/// A fixed-capacity binary min-heap over indices in a pinned caller-owned node
/// pool. `positions` is also pinned caller-owned storage and holds one pool
/// index per attached node; the embedded link carries the reverse position so
/// arbitrary removal and priority repair are O(log count). Queue operations
/// allocate nothing, never rehash or sleep, and never scan the node pool; only
/// the explicitly named rebuild and diagnostic validation have linear cost.
///
/// Priorities are copied nowhere: ordering reads each node's current
/// `heapPriority`. A caller that changes that field in the payload must call
/// `priorityDidChange` before any other heap operation. Equal priorities have
/// no FIFO or stability guarantee. Like the other intrusive kcore
/// collections, mutual exclusion is the caller's lock-domain responsibility.
@safe
public struct IntrusiveMinHeap<Node: IntrusiveHeapNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private let positions: UnsafeMutableBufferPointer<Int>
  public private(set) var count = 0

  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe nodes.count }
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var isFull: Bool { unsafe count == nodes.count }

  /// Pin the node pool and index storage for the heap's lifetime. Index
  /// storage must have exactly one slot per possible node: a shorter array
  /// would make fullness depend on aliasing policy, while a longer one invites
  /// accidental sharing. Every node must start detached. Initialization does
  /// not initialize payload storage and rewrites only the position array.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are initialized, pinned for the collection's lifetime and used by
  // nothing else; here they are read and written only over their own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    nodes: UnsafeMutableBufferPointer<Node>,
    positions: UnsafeMutableBufferPointer<Int>
  ) {
    guard positions.count == nodes.count else { return nil }
    for unsafe node in unsafe nodes where node.heapLink.position != -2 { return nil }
    for index in positions.indices { unsafe positions[index] = -1 }
    unsafe self.nodes = unsafe nodes
    unsafe self.positions = unsafe positions
  }

  /// Index of a minimum-priority attached node, if any. Equal minima have no
  /// stable selection order.
  // Invariant: `positions` has one slot per node and slots below `count` hold
  // attached indices; slot 0 is read only when `count` is not zero.
  @_semantics("tarwin.context.any")
  public func minimum() -> Int? {
    unsafe count == 0 ? nil : positions[0]
  }

  /// Whether this pool index is currently attached to the heap.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func contains(_ index: Int) -> Bool {
    unsafe nodes.indices.contains(index) && nodes[index].heapLink.position != -2
  }

  /// Insert one detached node. Duplicate priorities are valid. Failure leaves
  /// the node and heap unchanged and means an invalid index, an attached node
  /// or fixed-capacity exhaustion.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index),
      unsafe nodes[index].heapLink.position == -2,
      unsafe count < nodes.count
    else { return false }
    let position = count
    unsafe positions[position] = index
    unsafe nodes[index].heapLink.position = position
    count += 1
    bubbleUp(from: position)
    return true
  }

  /// Remove and detach a minimum-priority node, returning its pool index.
  @_semantics("tarwin.context.any")
  public mutating func popMinimum() -> Int? {
    guard count != 0 else { return nil }
    return removeAtPosition(0)
  }

  /// Remove one attached node by pool index. Cancellation of timer and
  /// scheduling records uses this path; it is logarithmic rather than a scan
  /// because the embedded link carries the exact heap position.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index) else { return false }
    let position = unsafe nodes[index].heapLink.position
    guard position >= 0, position < count, unsafe positions[position] == index else { return false }
    _ = removeAtPosition(position)
    return true
  }

  /// Detach every node and return the heap to empty. This is linear in the
  /// fixed pool capacity and is intended for controlled teardown or reuse of
  /// the whole pool, not ordinary removal-heavy operation. Unlike
  /// `drain(into:)`, it transfers no membership evidence and emits no
  /// priority order; it remains the whole-pool formatting operation when
  /// spare slots may also need their reverse links and positions rewritten.
  // Invariant: `nodes` and `positions` are the initializer's pinned,
  // exclusively owned storage; every write below is indexed by those buffers'
  // own indices, and their equal extent was checked at initialization.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    for index in unsafe nodes.indices {
      unsafe nodes[index].heapLink = IntrusiveHeapLink()
    }
    for position in unsafe positions.indices {
      unsafe positions[position] = -1
    }
    count = 0
  }

  /// Detach every live node into caller-owned output in nondecreasing
  /// priority order. Equal priorities retain this heap's ordinary unordered
  /// tie behavior; stability is deliberately not manufactured by teardown.
  /// `nil` means the output cannot hold the live population; in that case the
  /// heap is left completely unchanged. Otherwise every returned index names
  /// a node whose reverse position link is detached before `drain` returns,
  /// so controlled teardown can destroy or reuse exactly the nodes that had
  /// been linked without scanning detached pool slots.
  ///
  /// The output buffer is borrowed for the duration of the call and nothing
  /// retains it. Elements past the returned count are not written. Draining
  /// in priority order costs one logarithmic removal per live node. This is
  /// honest controlled-teardown evidence, not an ordinary removal-heavy
  /// operation; callers that do not need priority order can instead consume
  /// `popMinimum` as part of their normal queue protocol.
  // Invariant: The caller of this `@unsafe` method vouches that `output`
  // names initialized, exclusive storage for the duration of the call. The
  // capacity check happens before any mutation, the loop writes at most one
  // entry for each of the original live nodes, and every output write is
  // therefore inside the buffer. Node and position accesses are confined to
  // the initializer's pinned storage by `popMinimum`'s range and reverse-link
  // invariants.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    into output: UnsafeMutableBufferPointer<Int>
  ) -> Int? {
    guard output.count >= count else { return nil }
    let live = count
    var written = 0
    while written < live, let index = popMinimum() {
      unsafe output[written] = index
      written += 1
    }
    return written
  }

  /// Validate the exact forward/reverse index correspondence and heap ordering.
  /// This explicit diagnostic is O(capacity), allocates nothing and is not part
  /// of any hot operation; it exists for debug images and conformance tests.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    guard count >= 0, unsafe count <= nodes.count else { return false }
    for position in 0..<count {
      let node = unsafe positions[position]
      guard unsafe nodes.indices.contains(node), unsafe nodes[node].heapLink.position == position
      else { return false }
      if position != 0 {
        let parent = unsafe positions[(position - 1) / 2]
        guard unsafe nodes[parent].heapPriority <= nodes[node].heapPriority else { return false }
      }
    }
    for index in unsafe nodes.indices {
      let position = unsafe nodes[index].heapLink.position
      if position != -2 {
        guard position >= 0, position < count, unsafe positions[position] == index else {
          return false
        }
      }
    }
    for position in unsafe positions.indices where position >= count {
      guard unsafe positions[position] == -1 else { return false }
    }
    return true
  }

  /// Rebuild heap ordering in O(count) after a deliberate batch of priority
  /// changes. Single changes should use the logarithmic `priorityDidChange`;
  /// this whole-heap operation is explicit so its linear cost never hides in
  /// insertion, removal or lookup. Rebuild never attaches or detaches a node;
  /// it updates positions only through ordinary heap-order swaps.
  @_semantics("tarwin.context.any")
  public mutating func rebuild() {
    guard count > 1 else { return }
    var position = count / 2 - 1
    while true {
      siftDown(from: position)
      if position == 0 { return }
      position -= 1
    }
  }

  /// Restore ordering after the caller changed this attached node's priority.
  /// A node that moved upward during repair is not then moved down again from
  /// its stale original position: the reverse link is consulted after the
  /// upward pass, and the downward pass is normally a no-op in that case.
  /// Repair one node before the next payload mutation; use `rebuild` when a
  /// scheduler or timer composition deliberately batches several mutations.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func priorityDidChange(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index) else { return false }
    let position = unsafe nodes[index].heapLink.position
    guard position >= 0, position < count, unsafe positions[position] == index else { return false }
    bubbleUp(from: position)
    unsafe siftDown(from: nodes[index].heapLink.position)
    return true
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func publish(_ node: Int, at position: Int) {
    unsafe positions[position] = node
    unsafe nodes[node].heapLink.position = position
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func swapPositions(_ first: Int, _ second: Int) {
    let firstNode = unsafe positions[first]
    let secondNode = unsafe positions[second]
    publish(firstNode, at: second)
    publish(secondNode, at: first)
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func bubbleUp(from start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      let childNode = unsafe positions[child]
      let parentNode = unsafe positions[parent]
      guard unsafe nodes[childNode].heapPriority < nodes[parentNode].heapPriority else { return }
      swapPositions(child, parent)
      child = parent
    }
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func siftDown(from start: Int) {
    var parent = start
    while true {
      // A position this large cannot occur in addressable caller storage, but
      // returning keeps the operation total even for a corrupt foreign position
      // value instead of trapping on multiplication overflow.
      guard parent <= (Int.max - 2) / 2 else { return }
      let left = parent * 2 + 1
      let right = left + 1
      guard left < count else { return }

      var smallest = left
      if right < count,
        unsafe nodes[positions[right]].heapPriority < nodes[positions[left]].heapPriority
      {
        smallest = right
      }
      guard unsafe nodes[positions[smallest]].heapPriority < nodes[positions[parent]].heapPriority
      else { return }
      swapPositions(parent, smallest)
      parent = smallest
    }
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func removeAtPosition(_ position: Int) -> Int {
    let removed = unsafe positions[position]
    let lastPosition = count - 1
    let moved = unsafe positions[lastPosition]
    unsafe positions[lastPosition] = -1
    count -= 1
    unsafe nodes[removed].heapLink.position = -2

    if position != lastPosition {
      publish(moved, at: position)
      bubbleUp(from: position)
      unsafe siftDown(from: nodes[moved].heapLink.position)
    }
    return removed
  }
}
