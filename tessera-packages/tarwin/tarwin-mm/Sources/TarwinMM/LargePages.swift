import KCore

/// Opaque evidence that memory management has proved every §13.2 transparent
/// large-page precondition for one extent at one serialized instant: the
/// extent is inside one uniform mapping, aligned, fully populated and backed
/// by one physically contiguous run. Only `UserAddressSpace` can construct
/// this value; the architecture/translation owner presents it when merging
/// base translations into one large translation.
public struct LargePagePromotionProof: Equatable, Sendable {
  public let base: UInt64
  public let kind: LargePageKind
  public let size: UInt64

  init(base: UInt64, kind: LargePageKind, size: UInt64) {
    self.base = base
    self.kind = kind
    self.size = size
  }
}

/// Fixed caller-owned payload and index storage for one active transparent
/// large translation. Empty slots form an intrusive free list; active slots
/// form a base-address AVL tree. All links live in the slot, so promotion and
/// split never allocate or scan inactive capacity.
public struct LargePageTranslationSlot {
  fileprivate var active = false
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  fileprivate var kind = LargePageKind.none
  fileprivate var treeLeft = -1
  fileprivate var treeRight = -1
  fileprivate var treeHeight: UInt8 = 0
  fileprivate var freeNext = -1
  public init() {}
}

/// Per-address-space record of transparent large translations. This type is
/// the memory-policy half of §13.2's split/merge rule: promotion consumes a
/// proof produced by the fully populated mapping predicate, while any partial
/// unmap, protection change, decommit, copy-on-write or backing retarget must
/// split every overlapping large translation before exposing base-page state.
///
/// The architecture layer performs page-table writes and TLB invalidation in
/// the same serialized operation. Removal from this tracker is therefore the
/// memory-policy evidence that the large translation may never again satisfy
/// a fault; it is not itself the hardware invalidation.
///
/// No AVL helper recurses (§8.1 rule 5): each keeps its way down the tree in a
/// `TreePath` in its own frame, so the stack an operation takes is fixed
/// whatever the tree holds (§8.3).
public struct LargePageTranslationTracker: ~Copyable {
  private let slots: RecordTable<LargePageTranslationSlot>
  private var freeHead = -1
  private var treeRoot = -1
  private var live = 0

  /// AVL nodes inspected by the last mutation or overlap proof. These counts
  /// are conformance evidence that operations follow tree depth plus the
  /// number of translations actually split, not fixed-table capacity.
  public private(set) var lastMutationProbes = 0
  public private(set) var lastLookupProbes = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(slots: UnsafeMutableBufferPointer<LargePageTranslationSlot>) {
    self.slots = unsafe RecordTable(slots)
    for index in slots.indices {
      unsafe slots[index] = LargePageTranslationSlot()
      unsafe slots[index].freeNext = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  public borrowing func liveCount() -> Int { live }
  /// Whether one more translation can be recorded.
  public var hasRoom: Bool { freeHead >= 0 }

  private func slotEnd(_ slot: Int) -> UInt64 { slots[slot].base + slots[slot].size }

  private func height(_ slot: Int) -> Int {
    slot >= 0 ? Int(slots[slot].treeHeight) : 0
  }

  private func updateHeight(_ slot: Int) {
    slots[slot].treeHeight = UInt8(
      1 + max(height(slots[slot].treeLeft), height(slots[slot].treeRight)))
  }

  private func rotateLeft(_ root: Int) -> Int {
    let right = slots[root].treeRight
    let moved = slots[right].treeLeft
    slots[root].treeRight = moved
    slots[right].treeLeft = root
    updateHeight(root)
    updateHeight(right)
    return right
  }

  private func rotateRight(_ root: Int) -> Int {
    let left = slots[root].treeLeft
    let moved = slots[left].treeRight
    slots[root].treeLeft = moved
    slots[left].treeRight = root
    updateHeight(root)
    updateHeight(left)
    return left
  }

  private func rebalanced(_ root: Int) -> Int {
    updateHeight(root)
    let balance = height(slots[root].treeLeft) - height(slots[root].treeRight)
    if balance > 1 {
      let left = slots[root].treeLeft
      if height(slots[left].treeLeft) < height(slots[left].treeRight) {
        slots[root].treeLeft = rotateLeft(left)
      }
      return rotateRight(root)
    }
    if balance < -1 {
      let right = slots[root].treeRight
      if height(slots[right].treeRight) < height(slots[right].treeLeft) {
        slots[root].treeRight = rotateRight(right)
      }
      return rotateLeft(root)
    }
    return root
  }

  private func insertNode(_ root: Int, slot: Int, probes: inout Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      probes += 1
      path.push(node)
      node = slots[slot].base < slots[node].base ? slots[node].treeLeft : slots[node].treeRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if slots[slot].base < slots[parent].base {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  private func removeMinimum(
    _ root: Int, path: inout TreePath, probes: inout Int
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    probes += 1
    while slots[minimum].treeLeft >= 0 {
      path.push(minimum)
      minimum = slots[minimum].treeLeft
      probes += 1
    }
    var subtree = slots[minimum].treeRight
    while path.count > floor, let parent = path.pop() {
      slots[parent].treeLeft = subtree
      subtree = rebalanced(parent)
    }
    return (minimum, subtree)
  }

  private func removeNode(_ root: Int, base: UInt64, probes: inout Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      probes += 1
      let ordering = base == slots[node].base ? 0 : (base < slots[node].base ? -1 : 1)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? slots[node].treeLeft : slots[node].treeRight
    }
    guard node >= 0 else { return root }
    let left = slots[node].treeLeft
    let right = slots[node].treeRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeMinimum(right, path: &path, probes: &probes)
      slots[successor.minimum].treeLeft = left
      slots[successor.minimum].treeRight = successor.root
      subtree = rebalanced(successor.minimum)
    }
    while let parent = path.pop() {
      if (base == slots[parent].base ? 0 : (base < slots[parent].base ? -1 : 1)) < 0 {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  /// Greatest tree node whose base is at or below `base`. Because active
  /// extents are sorted and disjoint, this one predecessor is sufficient for
  /// both point lookup and overlap proof: a later extent cannot start before
  /// the query without itself being that predecessor.
  private func floorNode(_ base: UInt64, probes: inout Int) -> Int? {
    var cursor = treeRoot
    var result = -1
    while cursor >= 0 {
      probes += 1
      if slots[cursor].base == base { return cursor }
      if slots[cursor].base < base {
        result = cursor
        cursor = slots[cursor].treeRight
      } else {
        cursor = slots[cursor].treeLeft
      }
    }
    return result >= 0 ? result : nil
  }

  private func overlappingSlot(before end: UInt64, start: UInt64, probes: inout Int) -> Int? {
    guard end != 0, let slot = floorNode(end - 1, probes: &probes) else { return nil }
    return slots[slot].base < end && start < slotEnd(slot) ? slot : nil
  }

  private mutating func release(_ slot: Int) {
    slots[slot].active = false
    slots[slot].base = 0
    slots[slot].size = 0
    slots[slot].kind = .none
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 0
    slots[slot].freeNext = freeHead
    freeHead = slot
    live -= 1
  }

  /// Merge base translations into one transparent large translation. The
  /// proof binds the exact extent and kind; independently passing a mismatched
  /// architecture or an overlapping active translation fails closed. A nil
  /// return means no index state changed.
  @discardableResult
  public mutating func promote(
    _ proof: LargePagePromotionProof, architecture: MemoryArchitecture
  ) -> Bool {
    lastMutationProbes = 0
    guard proof.size != 0, proof.size == largePageSize(architecture, kind: proof.kind),
      alignedTo(proof.base, alignment: proof.size), validExtent(proof.base, length: proof.size),
      freeHead >= 0
    else { return false }
    var overlapProbes = 0
    guard overlappingSlot(before: proof.base + proof.size, start: proof.base, probes: &overlapProbes) == nil
    else {
      lastMutationProbes = overlapProbes
      return false
    }
    let slot = freeHead
    freeHead = slots[slot].freeNext
    slots[slot].freeNext = -1
    slots[slot].active = true
    slots[slot].base = proof.base
    slots[slot].size = proof.size
    slots[slot].kind = proof.kind
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 1
    var insertProbes = 0
    treeRoot = insertNode(treeRoot, slot: slot, probes: &insertProbes)
    live += 1
    lastMutationProbes = overlapProbes + insertProbes
    return true
  }

  /// Split every large translation intersecting the page-aligned byte range.
  /// The visitor receives each exact translation after it has been removed
  /// from the index and before the next one is examined; it owns the paired
  /// architecture page-table split and invalidation. Work is proportional to
  /// tree depth times the number of translations that genuinely intersect the
  /// mutation, never to unrelated promoted history.
  @discardableResult
  public mutating func splitIntersecting(
    base: UInt64, length: UInt64,
    visit: (UInt64, UInt64, LargePageKind) -> Void
  ) -> Int {
    lastMutationProbes = 0
    guard length != 0, validExtent(base, length: length) else { return 0 }
    let end = base + length
    var split = 0
    while true {
      var probes = 0
      guard let slot = overlappingSlot(before: end, start: base, probes: &probes)
      else {
        lastMutationProbes += probes
        break
      }
      let payload = (base: slots[slot].base, size: slots[slot].size, kind: slots[slot].kind)
      treeRoot = removeNode(treeRoot, base: payload.base, probes: &probes)
      release(slot)
      split += 1
      lastMutationProbes += probes
      visit(payload.base, payload.size, payload.kind)
    }
    return split
  }

  /// The lowest large translation that intersects [base, base+length), for
  /// an owner that walks the ones a range edit touched. One path down the
  /// tree.
  public mutating func firstIntersecting(
    base: UInt64, length: UInt64
  ) -> (base: UInt64, size: UInt64, kind: LargePageKind)? {
    var probes = 0
    defer { lastLookupProbes = probes }
    guard length != 0, validExtent(base, length: length) else { return nil }
    if let slot = floorNode(base, probes: &probes), base < slotEnd(slot) {
      return (slots[slot].base, slots[slot].size, slots[slot].kind)
    }
    // No translation holds `base`: the next one starts above it.
    var cursor = treeRoot
    var result = -1
    while cursor >= 0 {
      probes += 1
      if slots[cursor].base > base {
        result = cursor
        cursor = slots[cursor].treeLeft
      } else {
        cursor = slots[cursor].treeRight
      }
    }
    guard result >= 0, slots[result].base - base < length else { return nil }
    return (slots[result].base, slots[result].size, slots[result].kind)
  }

  /// Classify one address as large-translated or base-translated. The lookup
  /// follows only one AVL path. A hit reports the exact extent and kind; nil
  /// means no active large translation contains the address.
  public mutating func translation(
    at address: UInt64
  ) -> (base: UInt64, size: UInt64, kind: LargePageKind)? {
    var probes = 0
    defer { lastLookupProbes = probes }
    guard let slot = floorNode(address, probes: &probes), address < slotEnd(slot)
    else { return nil }
    return (slots[slot].base, slots[slot].size, slots[slot].kind)
  }
}
