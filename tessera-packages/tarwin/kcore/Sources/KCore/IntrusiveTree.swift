/// A link embedded in a caller-owned record. -2 is detached; -1 means no child
/// or parent. Height is maintained only while a node is attached.
public struct IntrusiveTreeLink {
  fileprivate var parent = -2
  fileprivate var left = -2
  fileprivate var right = -2
  fileprivate var height = 0
  public init() {}
}

public protocol IntrusiveTreeNode {
  var treeLink: IntrusiveTreeLink { get set }
  var treeKey: UInt64 { get }
}

/// An intrusive AVL tree keyed by UInt64. Indices are relative to the pinned
/// caller-owned node pool. No operation allocates; rebalancing is iterative.
public struct IntrusiveTree<Node: IntrusiveTreeNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private var root = -1
  public var isEmpty: Bool { root == -1 }

  /// Pin and exclusively serialize the node pool for the tree's lifetime.
  /// Only this tree may change tree links; remove every node before reuse.
  @unsafe public init?(nodes: UnsafeMutableBufferPointer<Node>) {
    for node in nodes where node.treeLink.parent != -2 { return nil }
    self.nodes = nodes
  }

  private func height(_ index: Int) -> Int {
    index >= 0 ? nodes[index].treeLink.height : 0
  }

  private mutating func updateHeight(_ index: Int) {
    nodes[index].treeLink.height = 1 + max(
      height(nodes[index].treeLink.left), height(nodes[index].treeLink.right))
  }

  private mutating func replaceChild(of parent: Int, old: Int, new: Int) {
    if parent == -1 {
      root = new
    } else if nodes[parent].treeLink.left == old {
      nodes[parent].treeLink.left = new
    } else {
      nodes[parent].treeLink.right = new
    }
  }

  private mutating func rotateLeft(_ index: Int) -> Int {
    let pivot = nodes[index].treeLink.right
    let moved = nodes[pivot].treeLink.left
    let parent = nodes[index].treeLink.parent
    nodes[pivot].treeLink.left = index
    nodes[pivot].treeLink.parent = parent
    nodes[index].treeLink.parent = pivot
    nodes[index].treeLink.right = moved
    if moved >= 0 { nodes[moved].treeLink.parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rotateRight(_ index: Int) -> Int {
    let pivot = nodes[index].treeLink.left
    let moved = nodes[pivot].treeLink.right
    let parent = nodes[index].treeLink.parent
    nodes[pivot].treeLink.right = index
    nodes[pivot].treeLink.parent = parent
    nodes[index].treeLink.parent = pivot
    nodes[index].treeLink.left = moved
    if moved >= 0 { nodes[moved].treeLink.parent = index }
    replaceChild(of: parent, old: index, new: pivot)
    updateHeight(index)
    updateHeight(pivot)
    return pivot
  }

  private mutating func rebalanced(_ index: Int) -> Int {
    updateHeight(index)
    let balance = height(nodes[index].treeLink.left) - height(nodes[index].treeLink.right)
    if balance > 1 {
      let left = nodes[index].treeLink.left
      if height(nodes[left].treeLink.left) < height(nodes[left].treeLink.right) {
        _ = rotateLeft(left)
      }
      return rotateRight(index)
    }
    if balance < -1 {
      let right = nodes[index].treeLink.right
      if height(nodes[right].treeLink.left) > height(nodes[right].treeLink.right) {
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
      index = nodes[repaired].treeLink.parent
    }
  }

  public func find(_ key: UInt64) -> Int? {
    var index = root
    while index >= 0 {
      let nodeKey = nodes[index].treeKey
      if key == nodeKey { return index }
      index = key < nodeKey ? nodes[index].treeLink.left : nodes[index].treeLink.right
    }
    return nil
  }

  public func minimum() -> Int? {
    guard root >= 0 else { return nil }
    var index = root
    while nodes[index].treeLink.left >= 0 { index = nodes[index].treeLink.left }
    return index
  }

  public func maximum() -> Int? {
    guard root >= 0 else { return nil }
    var index = root
    while nodes[index].treeLink.right >= 0 { index = nodes[index].treeLink.right }
    return index
  }

  /// In-order successor of an attached pool node in O(height). This is the
  /// ordered traversal primitive needed by range-oriented kernel collections;
  /// it performs no allocation and does not copy node storage.
  public func successor(of index: Int) -> Int? {
    guard nodes.indices.contains(index), nodes[index].treeLink.parent != -2 else { return nil }
    if nodes[index].treeLink.right >= 0 { return lowest(from: nodes[index].treeLink.right) }
    var child = index
    var parent = nodes[child].treeLink.parent
    while parent >= 0, nodes[parent].treeLink.right == child {
      child = parent
      parent = nodes[child].treeLink.parent
    }
    return parent >= 0 ? parent : nil
  }

  /// In-order predecessor of an attached pool node in O(height).
  public func predecessor(of index: Int) -> Int? {
    guard nodes.indices.contains(index), nodes[index].treeLink.parent != -2 else { return nil }
    if nodes[index].treeLink.left >= 0 {
      var cursor = nodes[index].treeLink.left
      while nodes[cursor].treeLink.right >= 0 { cursor = nodes[cursor].treeLink.right }
      return cursor
    }
    var child = index
    var parent = nodes[child].treeLink.parent
    while parent >= 0, nodes[parent].treeLink.left == child {
      child = parent
      parent = nodes[child].treeLink.parent
    }
    return parent >= 0 ? parent : nil
  }

  /// Insert a detached node. Duplicate keys are rejected without changing the
  /// node or tree, so callers can use keys as an ordering authority.
  public mutating func insert(_ index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].treeLink.parent == -2 else { return false }
    nodes[index].treeLink.left = -1
    nodes[index].treeLink.right = -1
    nodes[index].treeLink.height = 1
    guard root >= 0 else {
      nodes[index].treeLink.parent = -1
      root = index
      return true
    }
    var parent = -1
    var cursor = root
    let key = nodes[index].treeKey
    while cursor >= 0 {
      parent = cursor
      if key == nodes[cursor].treeKey {
        nodes[index].treeLink = IntrusiveTreeLink()
        return false
      }
      cursor = key < nodes[cursor].treeKey
        ? nodes[cursor].treeLink.left : nodes[cursor].treeLink.right
    }
    nodes[index].treeLink.parent = parent
    if key < nodes[parent].treeKey {
      nodes[parent].treeLink.left = index
    } else {
      nodes[parent].treeLink.right = index
    }
    rebalanceUpward(from: parent)
    return true
  }

  private func lowest(from start: Int) -> Int {
    var index = start
    while nodes[index].treeLink.left >= 0 { index = nodes[index].treeLink.left }
    return index
  }

  private mutating func transplant(_ old: Int, _ new: Int) {
    let parent = nodes[old].treeLink.parent
    if new >= 0 { nodes[new].treeLink.parent = parent }
    replaceChild(of: parent, old: old, new: new)
  }

  /// Remove an attached node by pool index. The node is detached even though
  /// rebalancing may rotate every remaining ancestor.
  public mutating func remove(_ index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].treeLink.parent != -2 else { return false }
    var repair = -1
    let left = nodes[index].treeLink.left
    let right = nodes[index].treeLink.right
    if left < 0 || right < 0 {
      let child = left >= 0 ? left : right
      repair = nodes[index].treeLink.parent
      transplant(index, child)
    } else {
      let successor = lowest(from: right)
      if nodes[successor].treeLink.parent != index {
        repair = nodes[successor].treeLink.parent
        transplant(successor, nodes[successor].treeLink.right)
        nodes[successor].treeLink.right = right
        nodes[right].treeLink.parent = successor
      } else {
        repair = successor
      }
      transplant(index, successor)
      nodes[successor].treeLink.left = left
      nodes[left].treeLink.parent = successor
      nodes[successor].treeLink.height = nodes[index].treeLink.height
    }
    nodes[index].treeLink = IntrusiveTreeLink()
    if repair >= 0 { rebalanceUpward(from: repair) }
    return true
  }

  /// Maximum possible height of a valid AVL tree whose node count is an Int.
  /// The minimum population of height 91 exceeds Int64.max, so no pool that
  /// Swift indexing can name grows deeper. This is the static recursion bound
  /// required by Tarwin §8.1; the same constant terminates corrupt cycles.
  public static var maximumHeight: Int { 90 }

  /// Diagnostic invariant check used by tests and kernel debug builds. AVL
  /// height is logarithmic; recursion depth is statically bounded above.
  public func validate() -> Bool {
    func check(_ index: Int, lower: UInt64?, upper: UInt64?, depth: Int) -> Bool {
      if index < 0 { return true }
      guard depth < Self.maximumHeight else { return false }
      let key = nodes[index].treeKey
      if let lower, key <= lower { return false }
      if let upper, key >= upper { return false }
      let left = nodes[index].treeLink.left
      let right = nodes[index].treeLink.right
      if left >= 0 && nodes[left].treeLink.parent != index { return false }
      if right >= 0 && nodes[right].treeLink.parent != index { return false }
      let lh = left >= 0 ? nodes[left].treeLink.height : 0
      let rh = right >= 0 ? nodes[right].treeLink.height : 0
      guard abs(lh - rh) <= 1, nodes[index].treeLink.height == 1 + max(lh, rh) else { return false }
      return check(left, lower: lower, upper: key, depth: depth + 1)
        && check(right, lower: key, upper: upper, depth: depth + 1)
    }
    if root >= 0 && nodes[root].treeLink.parent != -1 { return false }
    return check(root, lower: nil, upper: nil, depth: 0)
  }
}
