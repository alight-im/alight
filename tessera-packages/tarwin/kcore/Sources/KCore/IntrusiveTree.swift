/// A link embedded in a caller-owned record. -2 is detached; -1 means no child
/// or parent. Height is maintained only while a node is attached.
public struct IntrusiveTreeLink {
  fileprivate var parent = -2
  fileprivate var left = -2
  fileprivate var right = -2
  fileprivate var height = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveTreeNode {
  @_semantics("tarwin.context.any")
  var treeLink: IntrusiveTreeLink { get set }
  @_semantics("tarwin.context.any")
  var treeKey: UInt64 { get }
}

/// An intrusive AVL tree keyed by UInt64. Indices are relative to the pinned
/// caller-owned node pool. No operation allocates; rebalancing is iterative.
@safe
public struct IntrusiveTree<Node: IntrusiveTreeNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private var root = -1
  /// Number of attached nodes. The count is exact population evidence: it is
  /// maintained only after the structural insertion or removal succeeds and
  /// is independently checked by `validate`.
  public private(set) var count = 0
  /// Whether no nodes are attached.
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  /// Number of node slots in the caller-pinned pool. Reaching this population
  /// does not allocate; further insertions simply have no detached slot to
  /// accept unless the caller supplies a larger pool and constructs a new owner.
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe nodes.count }
  /// Whether every caller-pinned node slot is attached.
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var isFull: Bool { unsafe count == nodes.count }

  /// Pin and exclusively serialize the node pool for the tree's lifetime.
  /// Only this tree may change tree links; remove every node before reuse.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are initialized, pinned for the collection's lifetime and used by
  // nothing else; here they are read and written only over their own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for unsafe node in unsafe nodes where node.treeLink.parent != -2 { return nil }
    unsafe self.nodes = unsafe nodes
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private func height(_ index: Int) -> Int {
    unsafe index >= 0 ? nodes[index].treeLink.height : 0
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func updateHeight(_ index: Int) {
    unsafe nodes[index].treeLink.height =
      unsafe 1
      + max(
        height(nodes[index].treeLink.left), height(nodes[index].treeLink.right))
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func replaceChild(of parent: Int, old: Int, new: Int) {
    if parent == -1 {
      root = new
    } else if unsafe nodes[parent].treeLink.left == old {
      unsafe nodes[parent].treeLink.left = new
    } else {
      unsafe nodes[parent].treeLink.right = new
    }
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func rotateLeft(_ index: Int) -> Int {
    let pivot = unsafe nodes[index].treeLink.right
    let moved = unsafe nodes[pivot].treeLink.left
    let parent = unsafe nodes[index].treeLink.parent
    unsafe nodes[pivot].treeLink.left = index
    unsafe nodes[pivot].treeLink.parent = parent
    unsafe nodes[index].treeLink.parent = pivot
    unsafe nodes[index].treeLink.right = moved
    if moved >= 0 { unsafe nodes[moved].treeLink.parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func rotateRight(_ index: Int) -> Int {
    let pivot = unsafe nodes[index].treeLink.left
    let moved = unsafe nodes[pivot].treeLink.right
    let parent = unsafe nodes[index].treeLink.parent
    unsafe nodes[pivot].treeLink.right = index
    unsafe nodes[pivot].treeLink.parent = parent
    unsafe nodes[index].treeLink.parent = pivot
    unsafe nodes[index].treeLink.left = moved
    if moved >= 0 { unsafe nodes[moved].treeLink.parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func rebalanced(_ index: Int) -> Int {
    updateHeight(index)
    let balance = unsafe height(nodes[index].treeLink.left) - height(nodes[index].treeLink.right)
    if balance > 1 {
      let left = unsafe nodes[index].treeLink.left
      if unsafe height(nodes[left].treeLink.left) < height(nodes[left].treeLink.right) {
        _ = rotateLeft(left)
      }
      return rotateRight(index)
    }
    if balance < -1 {
      let right = unsafe nodes[index].treeLink.right
      if unsafe height(nodes[right].treeLink.left) > height(nodes[right].treeLink.right) {
        _ = rotateRight(right)
      }
      return rotateLeft(index)
    }
    return index
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func rebalanceUpward(from start: Int) {
    var index = start
    while index >= 0 {
      let repaired = rebalanced(index)
      index = unsafe nodes[repaired].treeLink.parent
    }
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func find(_ key: UInt64) -> Int? {
    var index = root
    while index >= 0 {
      let nodeKey = unsafe nodes[index].treeKey
      if key == nodeKey { return index }
      index = unsafe key < nodeKey ? nodes[index].treeLink.left : nodes[index].treeLink.right
    }
    return nil
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func minimum() -> Int? {
    guard root >= 0 else { return nil }
    var index = root
    while unsafe nodes[index].treeLink.left >= 0 { index = unsafe nodes[index].treeLink.left }
    return index
  }

  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func maximum() -> Int? {
    guard root >= 0 else { return nil }
    var index = root
    while unsafe nodes[index].treeLink.right >= 0 { index = unsafe nodes[index].treeLink.right }
    return index
  }

  /// First node whose key is greater than or equal to `key`, in O(height).
  /// This is the ordered insertion and range-start primitive: unlike exact
  /// `find`, it identifies where a key absent from the tree belongs without
  /// scanning unrelated nodes.
  // Invariant: `nodes` is the pinned exclusive pool of the initializer
  // contract. Every cursor starts as `root` or a child link of an attached
  // node, both range-checked at insertion; negative absence ends the walk.
  @_semantics("tarwin.context.any")
  public func lowerBound(of key: UInt64) -> Int? {
    var cursor = root
    var candidate = -1
    while cursor >= 0 {
      let nodeKey = unsafe nodes[cursor].treeKey
      if key == nodeKey { return cursor }
      if key < nodeKey {
        candidate = cursor
        cursor = unsafe nodes[cursor].treeLink.left
      } else {
        cursor = unsafe nodes[cursor].treeLink.right
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// First node whose key is strictly greater than `key`, in O(height). The
  /// half-open upper boundary it forms with `lowerBound` is exact for range
  /// scans and duplicate-free insertion positioning.
  // Invariant: `nodes` is the pinned exclusive pool of the initializer
  // contract. Every cursor starts as `root` or a child link of an attached
  // node, both range-checked at insertion; negative absence ends the walk.
  @_semantics("tarwin.context.any")
  public func upperBound(of key: UInt64) -> Int? {
    var cursor = root
    var candidate = -1
    while cursor >= 0 {
      let nodeKey = unsafe nodes[cursor].treeKey
      if key < nodeKey {
        candidate = cursor
        cursor = unsafe nodes[cursor].treeLink.left
      } else {
        cursor = unsafe nodes[cursor].treeLink.right
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Last node whose key is less than or equal to `key`, in O(height). This
  /// is the containment query of an ordered allocator or interval index when
  /// the exact start key may not be present.
  // Invariant: `nodes` is the pinned exclusive pool of the initializer
  // contract. Every cursor starts as `root` or a child link of an attached
  // node, both range-checked at insertion; negative absence ends the walk.
  @_semantics("tarwin.context.any")
  public func floor(of key: UInt64) -> Int? {
    var cursor = root
    var candidate = -1
    while cursor >= 0 {
      let nodeKey = unsafe nodes[cursor].treeKey
      if key == nodeKey { return cursor }
      if key < nodeKey {
        cursor = unsafe nodes[cursor].treeLink.left
      } else {
        candidate = cursor
        cursor = unsafe nodes[cursor].treeLink.right
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// In-order successor of an attached pool node in O(height). This is the
  /// ordered traversal primitive needed by range-oriented kernel collections;
  /// it performs no allocation and does not copy node storage.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func successor(of index: Int) -> Int? {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].treeLink.parent != -2 else {
      return nil
    }
    if unsafe nodes[index].treeLink.right >= 0 {
      return unsafe lowest(from: nodes[index].treeLink.right)
    }
    var child = index
    var parent = unsafe nodes[child].treeLink.parent
    while parent >= 0, unsafe nodes[parent].treeLink.right == child {
      child = parent
      parent = unsafe nodes[child].treeLink.parent
    }
    return parent >= 0 ? parent : nil
  }

  /// In-order predecessor of an attached pool node in O(height).
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func predecessor(of index: Int) -> Int? {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].treeLink.parent != -2 else {
      return nil
    }
    if unsafe nodes[index].treeLink.left >= 0 {
      var cursor = unsafe nodes[index].treeLink.left
      while unsafe nodes[cursor].treeLink.right >= 0 {
        cursor = unsafe nodes[cursor].treeLink.right
      }
      return cursor
    }
    var child = index
    var parent = unsafe nodes[child].treeLink.parent
    while parent >= 0, unsafe nodes[parent].treeLink.left == child {
      child = parent
      parent = unsafe nodes[child].treeLink.parent
    }
    return parent >= 0 ? parent : nil
  }

  /// Insert a detached node. Duplicate keys are rejected without changing the
  /// node or tree, so callers can use keys as an ordering authority.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].treeLink.parent == -2 else {
      return false
    }
    unsafe nodes[index].treeLink.left = -1
    unsafe nodes[index].treeLink.right = -1
    unsafe nodes[index].treeLink.height = 1
    guard root >= 0 else {
      unsafe nodes[index].treeLink.parent = -1
      root = index
      count = 1
      return true
    }
    var parent = -1
    var cursor = root
    let key = unsafe nodes[index].treeKey
    while cursor >= 0 {
      parent = cursor
      if unsafe key == nodes[cursor].treeKey {
        unsafe nodes[index].treeLink = IntrusiveTreeLink()
        return false
      }
      cursor =
        unsafe key < nodes[cursor].treeKey
        ? nodes[cursor].treeLink.left : nodes[cursor].treeLink.right
    }
    unsafe nodes[index].treeLink.parent = parent
    if unsafe key < nodes[parent].treeKey {
      unsafe nodes[parent].treeLink.left = index
    } else {
      unsafe nodes[parent].treeLink.right = index
    }
    rebalanceUpward(from: parent)
    count += 1
    return true
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private func lowest(from start: Int) -> Int {
    var index = start
    while unsafe nodes[index].treeLink.left >= 0 { index = unsafe nodes[index].treeLink.left }
    return index
  }

  // Invariant: Only this type's operations call this, with indices of attached
  // nodes (range-checked when attached) or after testing for the negative
  // sentinels; the pool is pinned and exclusively owned per the initializer's
  // contract.
  @_semantics("tarwin.context.any")
  private mutating func transplant(_ old: Int, _ new: Int) {
    let parent = unsafe nodes[old].treeLink.parent
    if new >= 0 { unsafe nodes[new].treeLink.parent = parent }
    replaceChild(of: parent, old: old, new: new)
  }

  /// Remove an attached node by pool index. The node is detached even though
  /// rebalancing may rotate every remaining ancestor.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].treeLink.parent != -2 else {
      return false
    }
    var repair = -1
    let left = unsafe nodes[index].treeLink.left
    let right = unsafe nodes[index].treeLink.right
    if left < 0 || right < 0 {
      let child = left >= 0 ? left : right
      repair = unsafe nodes[index].treeLink.parent
      transplant(index, child)
    } else {
      let successor = lowest(from: right)
      if unsafe nodes[successor].treeLink.parent != index {
        repair = unsafe nodes[successor].treeLink.parent
        unsafe transplant(successor, nodes[successor].treeLink.right)
        unsafe nodes[successor].treeLink.right = right
        unsafe nodes[right].treeLink.parent = successor
      } else {
        repair = successor
      }
      transplant(index, successor)
      unsafe nodes[successor].treeLink.left = left
      unsafe nodes[left].treeLink.parent = successor
      unsafe nodes[successor].treeLink.height = unsafe nodes[index].treeLink.height
    }
    unsafe nodes[index].treeLink = IntrusiveTreeLink()
    count -= 1
    if repair >= 0 { rebalanceUpward(from: repair) }
    return true
  }

  /// Detach every node and return the tree to empty. This is linear in the
  /// fixed pool capacity and is intended for controlled teardown or reuse of
  /// the whole pool, not ordinary removal-heavy operation. Unlike
  /// `drain(into:)`, it transfers no membership evidence and emits no key
  /// order; it remains the whole-pool formatting operation when spare slots
  /// may also need their links rewritten.
  // Invariant: `nodes` is the pool the initializer's caller pinned for this
  // collection's lifetime and gave it exclusive use of, links included; every
  // write below is indexed by the pinned pool's own indices.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    for index in unsafe nodes.indices {
      unsafe nodes[index].treeLink = IntrusiveTreeLink()
    }
    root = -1
    count = 0
  }

  /// Detach every live node into caller-owned output in ascending key order.
  /// `nil` means the output cannot hold the live population; in that case the
  /// tree is left completely unchanged. Otherwise every returned index names
  /// a node whose link is detached before `drain` returns, so controlled
  /// teardown can destroy or reuse exactly the nodes that had been linked
  /// without scanning detached pool slots.
  ///
  /// The output buffer is borrowed for the duration of the call and nothing
  /// retains it. Elements past the returned count are not written. The first
  /// pass is the ordinary in-order successor walk over the intact tree; only
  /// after every index has been recorded are the named links reset. A full
  /// successor iteration touches every tree edge a constant number of times,
  /// so both passes together are linear in the drained population rather
  /// than in unrelated spare pool capacity or population times tree height.
  /// The operation is intended for controlled teardown or ordered migration,
  /// not for ordinary removal-heavy operation.
  // Invariant: The caller of this `@unsafe` method vouches that `output`
  // names initialized, exclusive storage for the duration of the call. The
  // capacity check happens before any mutation, `written` never exceeds the
  // live population, and the recording and reread positions below are inside
  // the buffer. The tree is structurally unchanged during successor lookup;
  // child and parent indices came from insertions range-checked into the
  // pinned pool, and the reset pass uses only indices this operation itself
  // recorded from that live tree.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    into output: UnsafeMutableBufferPointer<Int>
  ) -> Int? {
    guard output.count >= count else { return nil }
    let live = count
    var written = 0
    var current = minimum()
    while let index = current, written < live {
      unsafe output[written] = index
      written += 1
      current = successor(of: index)
    }
    for position in 0..<written {
      let index = unsafe output[position]
      unsafe nodes[index].treeLink = IntrusiveTreeLink()
    }
    root = -1
    count = 0
    return written
  }

  /// Maximum possible height of a valid AVL tree whose node count is an Int.
  /// The minimum population of height 91 exceeds Int64.max, so no pool that
  /// Swift indexing can name grows deeper. This is the static recursion bound
  /// required by Tarwin §8.1; the same constant terminates corrupt cycles.
  @_semantics("tarwin.context.any")
  public static var maximumHeight: Int { 90 }

  /// Diagnostic invariant check used by tests and kernel debug builds. AVL
  /// height is logarithmic; recursion depth is statically bounded above.
  @_semantics("tarwin.context.any")
  public func validate() -> Bool {
    // Depths 0 through `maximumHeight` each hold one activation. The return
    // is the exact subtree population, or -1 for the first invariant failure;
    // population is part of validation because `count` is externally visible
    // evidence rather than a hint.
    // Invariant: Called only with `root` or a child link of an attached node,
    // both range-checked at insertion; negative (absent) indices return before
    // the pool is read.
    @_semantics("tarwin.context.any")
    @_semantics("tarwin.recursion.bound.91")
    func checkedPopulation(_ index: Int, lower: UInt64?, upper: UInt64?, depth: Int) -> Int {
      if index < 0 { return 0 }
      guard depth < Self.maximumHeight else { return -1 }
      let key = unsafe nodes[index].treeKey
      if let lower, key <= lower { return -1 }
      if let upper, key >= upper { return -1 }
      let left = unsafe nodes[index].treeLink.left
      let right = unsafe nodes[index].treeLink.right
      if unsafe left >= 0 && nodes[left].treeLink.parent != index { return -1 }
      if unsafe right >= 0 && nodes[right].treeLink.parent != index { return -1 }
      let lh = unsafe left >= 0 ? nodes[left].treeLink.height : 0
      let rh = unsafe right >= 0 ? nodes[right].treeLink.height : 0
      guard abs(lh - rh) <= 1, unsafe nodes[index].treeLink.height == 1 + max(lh, rh) else {
        return -1
      }
      let leftCount = checkedPopulation(left, lower: lower, upper: key, depth: depth + 1)
      if leftCount < 0 { return -1 }
      let rightCount = checkedPopulation(right, lower: key, upper: upper, depth: depth + 1)
      if rightCount < 0 { return -1 }
      return 1 + leftCount + rightCount
    }
    // Invariant: `root` is -1 or the index of an attached node, range-checked
    // when it was inserted; the negative case is tested first.
    if unsafe root >= 0 && nodes[root].treeLink.parent != -1 { return false }
    return checkedPopulation(root, lower: nil, upper: nil, depth: 0) == count
  }
}
