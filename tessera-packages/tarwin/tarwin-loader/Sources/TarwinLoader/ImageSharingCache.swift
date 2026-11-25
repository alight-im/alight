/// One caller-owned node in the per-train verified-image sharing cache.
///
/// `backingToken` is an opaque nonzero reference owned by the memory system.
/// It names the verified, relocation-complete backing whose read-only and
/// executable pages may be shared physically; writable pages are still mapped
/// copy-on-write according to the image's sharing classification. The loader
/// never interprets the token as a pointer and never exports backing memory
/// through the cache.
public struct ImageSharingCacheNode {
  public internal(set) var key: ImageSharingKey?
  public internal(set) var backingToken: UInt64
  public internal(set) var references: UInt64

  var parent = -2
  var left = -2
  var right = -2
  var height = 0
  var occupied = false
  var nextFree = -1

  public init() {
    key = nil
    backingToken = 0
    references = 0
  }
}

public enum ImageSharingCacheAcquire: Equatable {
  /// An existing verified ready image was retained. The backing-token closure
  /// was not invoked and no duplicate backing was produced.
  case existing(Int)
  /// A new cache entry was installed with one reference.
  case inserted(Int)
  /// Fixed caller-owned node storage is full; the backing-token closure was
  /// not invoked, so the caller has no unused backing object to destroy.
  case full
  /// The backing token was zero or the entry reference count overflowed.
  case invalid
}

/// Fixed-capacity AVL index of verified, relocation-complete images.
///
/// Section 7.2 sharing is keyed by the authenticated image digest and the
/// independently established running train. Lookup, insertion and eviction are
/// logarithmic in cache population and allocate nothing. The caller pins the
/// node storage for the cache's lifetime and serializes access with the
/// process/loader lock; indices are stable only while their entry remains
/// occupied. Releasing an index transfers ownership of one reference to the
/// cache contract: after release it may be evicted and the index reused.
public struct ImageSharingCache: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<ImageSharingCacheNode>
  private var root = -1
  private var freeHead = -1
  public private(set) var count = 0

  /// Take ownership of `nodes` as the cache's fixed node pool. The buffer
  /// must not overlap another live cache pool and must remain pinned and
  /// exclusively owned by this cache until the cache is destroyed.
  public init(nodes: UnsafeMutableBufferPointer<ImageSharingCacheNode>) {
    self.nodes = nodes
    guard !nodes.isEmpty else { return }
    for index in nodes.indices {
      nodes[index] = ImageSharingCacheNode()
      nodes[index].nextFree = index + 1 == nodes.count ? -1 : index + 1
    }
    freeHead = 0
  }

  private func compare(_ left: ImageSharingKey, _ right: ImageSharingKey) -> Int {
    if left.trainYear != right.trainYear { return left.trainYear < right.trainYear ? -1 : 1 }
    if left.trainMonth != right.trainMonth { return left.trainMonth < right.trainMonth ? -1 : 1 }
    if left.trainWeek != right.trainWeek { return left.trainWeek < right.trainWeek ? -1 : 1 }
    let a = left.image
    let b = right.image
    if a.w0 != b.w0 { return a.w0 < b.w0 ? -1 : 1 }
    if a.w1 != b.w1 { return a.w1 < b.w1 ? -1 : 1 }
    if a.w2 != b.w2 { return a.w2 < b.w2 ? -1 : 1 }
    if a.w3 != b.w3 { return a.w3 < b.w3 ? -1 : 1 }
    if a.w4 != b.w4 { return a.w4 < b.w4 ? -1 : 1 }
    if a.w5 != b.w5 { return a.w5 < b.w5 ? -1 : 1 }
    if a.w6 != b.w6 { return a.w6 < b.w6 ? -1 : 1 }
    if a.w7 != b.w7 { return a.w7 < b.w7 ? -1 : 1 }
    return 0
  }

  private func height(_ index: Int) -> Int {
    index >= 0 ? nodes[index].height : 0
  }

  private mutating func updateHeight(_ index: Int) {
    nodes[index].height = 1 + max(height(nodes[index].left), height(nodes[index].right))
  }

  private mutating func replaceChild(of parent: Int, old: Int, new: Int) {
    if parent == -1 {
      root = new
    } else if nodes[parent].left == old {
      nodes[parent].left = new
    } else {
      nodes[parent].right = new
    }
  }

  private mutating func rotateLeft(_ index: Int) -> Int {
    let pivot = nodes[index].right
    let moved = nodes[pivot].left
    let parent = nodes[index].parent
    nodes[pivot].left = index
    nodes[pivot].parent = parent
    nodes[index].parent = pivot
    nodes[index].right = moved
    if moved >= 0 { nodes[moved].parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rotateRight(_ index: Int) -> Int {
    let pivot = nodes[index].left
    let moved = nodes[pivot].right
    let parent = nodes[index].parent
    nodes[pivot].right = index
    nodes[pivot].parent = parent
    nodes[index].parent = pivot
    nodes[index].left = moved
    if moved >= 0 { nodes[moved].parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rebalanced(_ index: Int) -> Int {
    updateHeight(index)
    let balance = height(nodes[index].left) - height(nodes[index].right)
    if balance > 1 {
      let left = nodes[index].left
      if height(nodes[left].left) < height(nodes[left].right) {
        _ = rotateLeft(left)
      }
      return rotateRight(index)
    }
    if balance < -1 {
      let right = nodes[index].right
      if height(nodes[right].left) > height(nodes[right].right) {
        _ = rotateRight(right)
      }
      return rotateLeft(index)
    }
    return index
  }

  private mutating func rebalanceUpward(from start: Int) {
    var index = start
    while index >= 0 {
      let repaired = rebalanced(index)
      index = nodes[repaired].parent
    }
  }

  /// Find one occupied entry by exact train and authenticated image identity.
  public func find(_ key: ImageSharingKey) -> Int? {
    var index = root
    while index >= 0 {
      guard let nodeKey = nodes[index].key else { return nil }
      let order = compare(key, nodeKey)
      if order == 0 { return index }
      index = order < 0 ? nodes[index].left : nodes[index].right
    }
    return nil
  }

  public func backingToken(at index: Int) -> UInt64? {
    guard nodes.indices.contains(index), nodes[index].occupied else { return nil }
    return nodes[index].backingToken
  }

  public func references(at index: Int) -> UInt64? {
    guard nodes.indices.contains(index), nodes[index].occupied else { return nil }
    return nodes[index].references
  }

  private mutating func insertTree(_ index: Int, key: ImageSharingKey) -> Bool {
    nodes[index].left = -1
    nodes[index].right = -1
    nodes[index].height = 1
    guard root >= 0 else {
      nodes[index].parent = -1
      root = index
      return true
    }
    var parent = -1
    var cursor = root
    while cursor >= 0 {
      parent = cursor
      // Duplicates are found before insertion by acquireVerifiedReady. If
      // caller-owned links have been corrupted, refuse to link a second
      // ambiguous entry but leave the existing tree untouched.
      guard let nodeKey = nodes[cursor].key else {
        nodes[index].parent = -2
        nodes[index].left = -2
        nodes[index].right = -2
        nodes[index].height = 0
        return false
      }
      let order = compare(key, nodeKey)
      guard order != 0 else {
        nodes[index].parent = -2
        nodes[index].left = -2
        nodes[index].right = -2
        nodes[index].height = 0
        return false
      }
      cursor = order < 0 ? nodes[cursor].left : nodes[cursor].right
    }
    guard let parentKey = nodes[parent].key else { return false }
    nodes[index].parent = parent
    if compare(key, parentKey) < 0 {
      nodes[parent].left = index
    } else {
      nodes[parent].right = index
    }
    rebalanceUpward(from: parent)
    return true
  }

  /// Acquire the verified ready image for one process mapping.
  ///
  /// The caller invokes this only after signature, train, revocation, target,
  /// loader-record and RELRO-ready validation have all succeeded. When the
  /// image is already cached, its reference count is incremented and
  /// `makeBackingToken` is not invoked. When it is absent, the closure must
  /// return the memory system's nonzero backing token for the same verified
  /// image; a zero token fails closed without installing an entry.
  public mutating func acquireVerifiedReady(
    _ key: ImageSharingKey, backingToken makeBackingToken: () -> UInt64
  ) -> ImageSharingCacheAcquire {
    if let existing = find(key) {
      guard nodes[existing].references < UInt64.max else { return .invalid }
      nodes[existing].references += 1
      return .existing(existing)
    }
    guard freeHead >= 0 else { return .full }
    let token = makeBackingToken()
    guard token != 0 else { return .invalid }
    let index = freeHead
    freeHead = nodes[index].nextFree
    nodes[index].key = key
    nodes[index].backingToken = token
    nodes[index].references = 1
    nodes[index].occupied = true
    nodes[index].nextFree = -1
    guard insertTree(index, key: key) else {
      nodes[index] = ImageSharingCacheNode()
      nodes[index].nextFree = freeHead
      freeHead = index
      return .invalid
    }
    count += 1
    return .inserted(index)
  }

  /// Release one process reference. A zero-reference entry stays cached so a
  /// later process can reuse the same backing without reauthentication; the
  /// memory owner decides when eviction is necessary.
  public mutating func release(at index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].occupied,
      nodes[index].references != 0
    else { return false }
    nodes[index].references -= 1
    return true
  }

  private func lowest(from start: Int) -> Int {
    var index = start
    while nodes[index].left >= 0 { index = nodes[index].left }
    return index
  }

  private mutating func transplant(_ old: Int, _ new: Int) {
    let parent = nodes[old].parent
    if new >= 0 { nodes[new].parent = parent }
    replaceChild(of: parent, old: old, new: new)
  }

  /// Evict an unreferenced entry under memory-owner control. Shared backing
  /// cannot disappear beneath a process: entries with any reference are
  /// refused. The backing token is returned to the caller through `backingToken`
  /// before eviction; after true the token's owner may release that backing.
  public mutating func evictUnreferenced(at index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].occupied,
      nodes[index].references == 0
    else { return false }

    var repair = -1
    let left = nodes[index].left
    let right = nodes[index].right
    if left < 0 || right < 0 {
      let child = left >= 0 ? left : right
      repair = nodes[index].parent
      transplant(index, child)
    } else {
      let successor = lowest(from: right)
      if nodes[successor].parent != index {
        repair = nodes[successor].parent
        transplant(successor, nodes[successor].right)
        nodes[successor].right = right
        nodes[right].parent = successor
      } else {
        repair = successor
      }
      transplant(index, successor)
      nodes[successor].left = left
      nodes[left].parent = successor
      nodes[successor].height = nodes[index].height
    }

    nodes[index] = ImageSharingCacheNode()
    nodes[index].nextFree = freeHead
    freeHead = index
    count -= 1
    if repair >= 0 { rebalanceUpward(from: repair) }
    return true
  }

  /// Diagnostic invariant check for tests and kernel debug builds. Besides
  /// AVL shape and parent links this proves that occupied entries have the
  /// nonzero backing and reference invariants the sharing contract requires.
  public func validate() -> Bool {
    var seen = 0

    // A valid AVL whose population is an Int has height at most 90: the
    // minimum population of height 91 exceeds Int64.max. Depths 0 through 90
    // each hold one activation, the last only to reject a corrupt tree.
    @_semantics("tarwin.recursion.bound.91")
    func check(
      _ index: Int, minimum: ImageSharingKey?, maximum: ImageSharingKey?,
      seen: inout Int, depth: Int
    ) -> Bool {
      if index < 0 { return true }
      guard depth < 90, nodes.indices.contains(index), nodes[index].occupied,
        let key = nodes[index].key, nodes[index].backingToken != 0
      else { return false }
      if let minimum, compare(key, minimum) <= 0 { return false }
      if let maximum, compare(key, maximum) >= 0 { return false }
      seen += 1
      let left = nodes[index].left
      let right = nodes[index].right
      if left >= 0 && nodes[left].parent != index { return false }
      if right >= 0 && nodes[right].parent != index { return false }
      let leftHeight = height(left)
      let rightHeight = height(right)
      guard abs(leftHeight - rightHeight) <= 1,
        nodes[index].height == 1 + max(leftHeight, rightHeight)
      else { return false }
      return check(left, minimum: minimum, maximum: key, seen: &seen, depth: depth + 1)
        && check(right, minimum: key, maximum: maximum, seen: &seen, depth: depth + 1)
    }

    if root >= 0 {
      guard nodes[root].parent == -1,
        check(root, minimum: nil, maximum: nil, seen: &seen, depth: 0), seen == count
      else { return false }
    } else {
      guard root == -1, count == 0 else { return false }
    }

    var freeCount = 0
    var free = freeHead
    while free >= 0 {
      guard nodes.indices.contains(free), !nodes[free].occupied,
        nodes[free].key == nil, nodes[free].backingToken == 0,
        nodes[free].references == 0
      else { return false }
      freeCount += 1
      guard freeCount <= nodes.count else { return false }
      free = nodes[free].nextFree
    }
    return freeCount + count == nodes.count
  }
}
