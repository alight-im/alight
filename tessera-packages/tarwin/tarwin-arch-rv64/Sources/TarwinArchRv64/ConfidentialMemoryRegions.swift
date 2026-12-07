/// Fixed-storage guest-physical confidential-memory region table for CoVE.
///
/// The CoVE host ABI requires declared TVM memory regions not to overlap and
/// requires measured or demand-zero mappings to lie inside a declared region.
/// A sorted array would make insertion cost grow linearly with the number of
/// regions and a linked tree without balancing would let adversarial insertion
/// order do the same. This table is therefore a fixed-capacity AVL tree in
/// caller-pinned storage: lookup is logarithmic in the live region count and
/// insertion has the same bound plus a constant number of rotations.
///
/// The backing is exactly five UInt64 words per node: base, length, left,
/// right and height. Node zero is not special; the empty link is UInt64.max.
/// The table never allocates and never reads memory outside the backing the
/// composition pins for it. Destroying or unpinning that backing while the
/// table exists is a composition memory-safety violation.
@unsafe public struct RvCoveMemoryRegionTable {
  private static let nodeWords = 5
  private static let baseWord = 0
  private static let lengthWord = 1
  private static let leftWord = 2
  private static let rightWord = 3
  private static let heightWord = 4
  private static let empty = UInt64.max

  private let words: UnsafeMutableBufferPointer<UInt64>
  private var root = empty
  public private(set) var count = 0
  public let capacity: Int
  public let guestPhysicalBits: UInt8

  /// Create an empty table over caller-pinned backing. The backing is cleared
  /// once here; after that every word is written only through the tree's own
  /// linking operations. `guestPhysicalBits` is implemented machine evidence,
  /// normally the width admitted by the TVM's G-stage translation mode.
  // Invariant: The initializer requires a non-null backing whose length is a
  // nonzero whole number of five-word nodes. Every index computed below is
  // node * 5 + field for node < capacity, and therefore inside that backing.
  // The caller vouches that the backing is exclusively owned and pinned for
  // the table's lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    backing: UnsafeMutableBufferPointer<UInt64>, guestPhysicalBits: UInt8
  ) {
    guard backing.baseAddress != nil,
      backing.count >= Self.nodeWords,
      backing.count % Self.nodeWords == 0,
      guestPhysicalBits > 0, guestPhysicalBits <= 64
    else { return nil }
    unsafe self.words = backing
    capacity = backing.count / Self.nodeWords
    self.guestPhysicalBits = guestPhysicalBits
    unsafe backing.initialize(repeating: 0)
  }

  // Invariant: `node < UInt64(capacity)` is a precondition established by the
  // tree's links or by count; node * 5 + field remains inside the backing.
  @_semantics("tarwin.context.any")
  private func word(_ node: UInt64, _ field: Int) -> UInt64 {
    unsafe words[Int(node) * Self.nodeWords + field]
  }

  // Invariant: same bounds as `word`; the write changes exactly one node
  // field inside the pinned backing.
  @_semantics("tarwin.context.any")
  private func setWord(_ node: UInt64, _ field: Int, _ value: UInt64) {
    unsafe words[Int(node) * Self.nodeWords + field] = value
  }

  @_semantics("tarwin.context.any")
  private func height(_ node: UInt64) -> UInt64 {
    node == Self.empty ? 0 : word(node, Self.heightWord)
  }

  @_semantics("tarwin.context.any")
  private func updateHeight(_ node: UInt64) {
    let left = height(word(node, Self.leftWord))
    let right = height(word(node, Self.rightWord))
    setWord(node, Self.heightWord, (left > right ? left : right) + 1)
  }

  /// Rotate the clockwise-heavy subtree rooted at `node` left and return its
  /// new root. Parent-link repair is deliberately outside this helper because
  /// the caller knows whether the old root was the tree root or which child of
  /// the next path entry it was.
  @_semantics("tarwin.context.any")
  private func rotateLeft(_ node: UInt64) -> UInt64 {
    let pivot = word(node, Self.rightWord)
    let moved = word(pivot, Self.leftWord)
    setWord(node, Self.rightWord, moved)
    setWord(pivot, Self.leftWord, node)
    updateHeight(node)
    updateHeight(pivot)
    return pivot
  }

  /// Rotate the counterclockwise-heavy subtree rooted at `node` right and
  /// return its new root, with the same parent-link contract as `rotateLeft`.
  @_semantics("tarwin.context.any")
  private func rotateRight(_ node: UInt64) -> UInt64 {
    let pivot = word(node, Self.leftWord)
    let moved = word(pivot, Self.rightWord)
    setWord(node, Self.leftWord, moved)
    setWord(pivot, Self.rightWord, node)
    updateHeight(node)
    updateHeight(pivot)
    return pivot
  }

  /// Validate one end-exclusive range against the table's implemented guest
  /// physical width. This helper is private because insertion and lookup both
  /// need the exact end for ordering, not merely a Boolean.
  @_semantics("tarwin.context.any")
  private func validEnd(base: UInt64, length: UInt64) -> UInt64? {
    guard base & 4095 == 0, length != 0, length & 4095 == 0 else { return nil }
    let (end, overflow) = base.addingReportingOverflow(length)
    guard !overflow else { return nil }
    if guestPhysicalBits < 64 {
      let limit = UInt64(1) << UInt64(guestPhysicalBits)
      guard end <= limit else { return nil }
    }
    return end
  }

  /// Insert one non-overlapping end-exclusive region. False means malformed
  /// geometry, overlap with live state, exhausted fixed capacity or corrupted
  /// tree depth; in every false case the tree is unchanged. The AVL rebalance
  /// uses an explicit sixty-four-entry path, which is larger than the maximum
  /// possible height of any AVL tree representable in memory on rv64.
  // Invariant: `path` entries written during descent are exactly the nodes
  // whose fields are rebalanced. Node indices are either empty, less than
  // count for existing nodes, or the newly allocated index count; all are
  // below capacity before field access.
  @_semantics("tarwin.context.any")
  public mutating func insert(base: UInt64, length: UInt64) -> Bool {
    guard let end = validEnd(base: base, length: length), count < capacity
    else { return false }

    var path = InlineArray<64, UInt64>(repeating: Self.empty)
    var depth = 0
    var current = root
    while current != Self.empty {
      if depth == 64 { return false }
      let currentBase = word(current, Self.baseWord)
      let currentEnd = currentBase + word(current, Self.lengthWord)
      if end <= currentBase {
        path[depth] = current
        depth += 1
        current = word(current, Self.leftWord)
      } else if base >= currentEnd {
        path[depth] = current
        depth += 1
        current = word(current, Self.rightWord)
      } else {
        return false
      }
    }

    let newNode = UInt64(count)
    setWord(newNode, Self.baseWord, base)
    setWord(newNode, Self.lengthWord, length)
    setWord(newNode, Self.leftWord, Self.empty)
    setWord(newNode, Self.rightWord, Self.empty)
    setWord(newNode, Self.heightWord, 1)
    count += 1

    if depth == 0 {
      root = newNode
      return true
    }

    let parent = path[depth - 1]
    if base < word(parent, Self.baseWord) {
      setWord(parent, Self.leftWord, newNode)
    } else {
      setWord(parent, Self.rightWord, newNode)
    }

    var level = depth
    while level > 0 {
      level -= 1
      let node = path[level]
      updateHeight(node)
      let leftNode = word(node, Self.leftWord)
      let rightNode = word(node, Self.rightWord)
      let leftHeight = height(leftNode)
      let rightHeight = height(rightNode)
      var replacement = node

      if leftHeight > rightHeight + 1 {
        if height(word(leftNode, Self.leftWord)) < height(word(leftNode, Self.rightWord)) {
          setWord(node, Self.leftWord, rotateLeft(leftNode))
        }
        replacement = rotateRight(node)
      } else if rightHeight > leftHeight + 1 {
        if height(word(rightNode, Self.rightWord)) < height(word(rightNode, Self.leftWord)) {
          setWord(node, Self.rightWord, rotateRight(rightNode))
        }
        replacement = rotateLeft(node)
      }

      if replacement != node {
        if level == 0 {
          root = replacement
        } else {
          let ancestor = path[level - 1]
          if word(ancestor, Self.leftWord) == node {
            setWord(ancestor, Self.leftWord, replacement)
          } else {
            setWord(ancestor, Self.rightWord, replacement)
          }
        }
      }
    }
    return true
  }

  /// Whether the region could be inserted into the current tree without
  /// overlap or capacity failure. The firmware call that adds a region is
  /// ordered between this proof and `insert`; because the caller owns the
  /// table across that sequence, insertion then cannot fail except through
  /// memory corruption or a bug in this tree, both of which are machine faults.
  @_semantics("tarwin.context.any")
  public func canInsert(base: UInt64, length: UInt64) -> Bool {
    guard let end = validEnd(base: base, length: length), count < capacity
    else { return false }
    var current = root
    while current != Self.empty {
      let currentBase = word(current, Self.baseWord)
      let currentEnd = currentBase + word(current, Self.lengthWord)
      if end <= currentBase {
        current = word(current, Self.leftWord)
      } else if base >= currentEnd {
        current = word(current, Self.rightWord)
      } else {
        return false
      }
    }
    return true
  }

  /// Whether `[base, end)` is wholly contained in one live region. Lookup is
  /// a downward AVL walk using the non-overlap invariant: if the target ends
  /// at or before a node's base it can only be on the left; if it starts at or
  /// after that node's end it can only be on the right; otherwise it overlaps
  /// that node and is contained exactly when both ends are inside it.
  @_semantics("tarwin.context.any")
  public func containsRange(base: UInt64, end: UInt64) -> Bool {
    guard end > base else { return false }
    var current = root
    while current != Self.empty {
      let currentBase = word(current, Self.baseWord)
      let currentEnd = currentBase + word(current, Self.lengthWord)
      if end <= currentBase {
        current = word(current, Self.leftWord)
      } else if base >= currentEnd {
        current = word(current, Self.rightWord)
      } else {
        return base >= currentBase && end <= currentEnd
      }
    }
    return false
  }

  /// Whether `[base, end)` intersects any live region. This is used to audit
  /// shared-memory or MMIO placement without mutating confidential-region
  /// state; overlap is evidence for a composition refusal, never merging.
  @_semantics("tarwin.context.any")
  public func overlaps(base: UInt64, end: UInt64) -> Bool {
    guard end > base else { return false }
    var current = root
    while current != Self.empty {
      let currentBase = word(current, Self.baseWord)
      let currentEnd = currentBase + word(current, Self.lengthWord)
      if end <= currentBase {
        current = word(current, Self.leftWord)
      } else if base >= currentEnd {
        current = word(current, Self.rightWord)
      } else {
        return true
      }
    }
    return false
  }

  /// Height of the root. This is diagnostic evidence for the fixed-storage
  /// balanced-tree contract; production lookup does not depend on it.
  @_semantics("tarwin.context.any")
  public var height: UInt64 { height(root) }

  /// Walk the tree in key order with an explicit sixty-four-node stack and
  /// prove that every node is visited once, bases strictly ascend and adjacent
  /// regions neither overlap nor appear out of order. This is a behavioral
  /// invariant checker used by tests and audit compositions, not a mutation
  /// fast path.
  // Invariant: The AVL shape enforced at insertion is height below 64, so the
  // fixed path stack covers every left descent. If corruption makes that false
  // the walk refuses rather than reading outside the fixed array.
  @_semantics("tarwin.context.any")
  public func hasValidOrdering() -> Bool {
    var stack = InlineArray<64, UInt64>(repeating: Self.empty)
    var depth = 0
    var current = root
    var seen = 0
    var previousBase: UInt64 = 0
    var previousEnd: UInt64 = 0
    var havePrevious = false

    while current != Self.empty || depth > 0 {
      while current != Self.empty {
        if depth == 64 { return false }
        stack[depth] = current
        depth += 1
        current = word(current, Self.leftWord)
      }
      guard depth > 0 else { return false }
      depth -= 1
      let node = stack[depth]
      let base = word(node, Self.baseWord)
      let length = word(node, Self.lengthWord)
      guard length != 0, base + length > base else { return false }
      if havePrevious {
        guard previousEnd <= base, previousBase < base else { return false }
      }
      previousBase = base
      previousEnd = base + length
      havePrevious = true
      seen += 1
      current = word(node, Self.rightWord)
    }
    return seen == count
  }
}
