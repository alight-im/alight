/// A balanced interval index over non-overlapping, page-aligned guest
/// ranges. Lookup, insertion and removal follow the height of the tree rather
/// than the number of unrelated ranges in an address space. This is host-side
/// bookkeeping only; the kernel's own structures remain allocation-free.
final class HostedRangeIndex<Element> {
  struct Located {
    let range: Range<UInt64>
    let element: Element
  }

  private final class Node {
    var base: UInt64
    var upper: UInt64
    var element: Element
    var left: Node?
    var right: Node?
    var height: Int

    init(base: UInt64, upper: UInt64, element: Element) {
      self.base = base
      self.upper = upper
      self.element = element
      height = 1
    }

    var range: Range<UInt64> { base..<upper }

    func updateHeight() {
      height = max(left?.height ?? 0, right?.height ?? 0) + 1
    }
  }

  private var root: Node?
  private(set) var count = 0

  /// Nodes examined by the latest point lookup. Test instrumentation for
  /// scale evidence; production behavior does not depend on it.
  private(set) var lastFindProbes = 0

  /// Insert `range` with its element. False means the range is malformed or
  /// overlaps an existing one; the index is unchanged then.
  @discardableResult
  func insert(_ range: Range<UInt64>, element: Element) -> Bool {
    guard !range.isEmpty, range.lowerBound < range.upperBound else { return false }
    var inserted = false
    root = insert(root, range: range, element: element, inserted: &inserted)
    if inserted { count += 1 }
    return inserted
  }

  /// Remove the exact range beginning at `base` and return its element.
  @discardableResult
  func remove(base: UInt64) -> Element? {
    var removed: Element?
    root = remove(root, base: base, removed: &removed)
    if removed != nil { count -= 1 }
    return removed
  }

  /// The element whose range contains `address`.
  func find(containing address: UInt64) -> Element? {
    var probes = 0
    var node = root
    while let current = node {
      probes += 1
      if address < current.base {
        node = current.left
      } else if address >= current.upper {
        node = current.right
      } else {
        lastFindProbes = probes
        return current.element
      }
    }
    lastFindProbes = probes
    return nil
  }

  /// Whether any indexed range overlaps `range`.
  func overlaps(_ range: Range<UInt64>) -> Bool {
    guard !range.isEmpty else { return false }
    var node = root
    while let current = node {
      if range.upperBound <= current.base {
        node = current.left
      } else if range.lowerBound >= current.upper {
        node = current.right
      } else {
        return true
      }
    }
    return false
  }

  /// Every indexed range overlapping `range`, in address order. The walk
  /// prunes disjoint subtrees, so its cost follows the answer plus the tree
  /// height rather than unrelated occupancy.
  func elementsOverlapping(_ range: Range<UInt64>) -> [Located] {
    guard !range.isEmpty else { return [] }
    var elements: [Located] = []
    collectOverlapping(root, range: range, into: &elements)
    return elements
  }

  /// Visit every range in address order.
  func forEach(_ body: (Range<UInt64>, Element) -> Void) {
    forEach(root, body)
  }

  private func insert(
    _ node: Node?, range: Range<UInt64>, element: Element, inserted: inout Bool
  ) -> Node {
    guard let node else {
      inserted = true
      return Node(base: range.lowerBound, upper: range.upperBound, element: element)
    }
    if range.upperBound <= node.base {
      node.left = insert(node.left, range: range, element: element, inserted: &inserted)
    } else if range.lowerBound >= node.upper {
      node.right = insert(node.right, range: range, element: element, inserted: &inserted)
    } else {
      return node
    }
    return rebalanced(node)
  }

  private func remove(_ node: Node?, base: UInt64, removed: inout Element?) -> Node? {
    guard let node else { return nil }
    if base < node.base {
      node.left = remove(node.left, base: base, removed: &removed)
      return rebalanced(node)
    }
    if base > node.base {
      node.right = remove(node.right, base: base, removed: &removed)
      return rebalanced(node)
    }

    removed = node.element
    guard let left = node.left else { return node.right }
    guard let right = node.right else { return left }

    var successor = right
    while let next = successor.left { successor = next }
    node.base = successor.base
    node.upper = successor.upper
    node.element = successor.element
    var successorElement: Element?
    node.right = remove(right, base: successor.base, removed: &successorElement)
    return rebalanced(node)
  }

  private func rebalanced(_ node: Node) -> Node {
    node.updateHeight()
    let balance = (node.left?.height ?? 0) - (node.right?.height ?? 0)
    if balance > 1 {
      if let left = node.left, (left.left?.height ?? 0) < (left.right?.height ?? 0) {
        node.left = rotateLeft(left)
      }
      return rotateRight(node)
    }
    if balance < -1 {
      if let right = node.right, (right.right?.height ?? 0) < (right.left?.height ?? 0) {
        node.right = rotateRight(right)
      }
      return rotateLeft(node)
    }
    return node
  }

  private func rotateLeft(_ node: Node) -> Node {
    guard let right = node.right else { return node }
    node.right = right.left
    right.left = node
    node.updateHeight()
    right.updateHeight()
    return right
  }

  private func rotateRight(_ node: Node) -> Node {
    guard let left = node.left else { return node }
    node.left = left.right
    left.right = node
    node.updateHeight()
    left.updateHeight()
    return left
  }

  private func collectOverlapping(
    _ node: Node?, range: Range<UInt64>, into elements: inout [Located]
  ) {
    guard let node else { return }
    if node.upper > range.lowerBound {
      collectOverlapping(node.left, range: range, into: &elements)
    }
    if node.range.overlaps(range) {
      elements.append(Located(range: node.range, element: node.element))
    }
    if node.base < range.upperBound {
      collectOverlapping(node.right, range: range, into: &elements)
    }
  }

  private func forEach(_ node: Node?, _ body: (Range<UInt64>, Element) -> Void) {
    guard let node else { return }
    forEach(node.left, body)
    body(node.range, node.element)
    forEach(node.right, body)
  }
}
