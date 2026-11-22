/// Debug-image lock-order validation state.
///
/// The validator records directed edges `outer -> inner` when `inner` is
/// acquired while `outer` is held. A proposed acquisition is rejected before
/// its edge is inserted when that edge would close a directed cycle. The state
/// is deliberately fixed-size and non-allocating: lock-class identities are
/// interned in a 256-entry table and the order graph is a 256-by-256 bit
/// matrix. A context carries the lock classes held by one execution context in
/// a 64-entry inline stack.
///
/// This type is the synchronization-independent core used by debug images.
/// Composition must serialize calls to one domain (a small debug-only spin
/// lock is sufficient) and must validate an acquisition before the primitive
/// can block. Release validation runs after the primitive's release. Keeping
/// that serialization outside the graph avoids hiding a second locking
/// discipline inside the validator itself.
public enum KernelLockOrderFailure: UInt8, Equatable, Sendable {
  /// Zero is not a lock class; it is the empty slot value in fixed storage.
  case invalidClass = 0
  /// The context contains a class this domain has never acquired. Mixing
  /// domains would make previously recorded order edges invisible.
  case foreignContext = 1
  /// Kernel locks are non-recursive unless their own contract explicitly
  /// exempts them from lock-order validation.
  case selfNesting = 2
  /// Inserting the acquisition order would close a directed cycle.
  case cycle = 3
  /// The execution context already holds the fixed maximum number of locks.
  case contextFull = 4
  /// The fixed intern table has no room for another lock class.
  case classTableFull = 5
  /// Release did not name a class held by the context.
  case notHeld = 6
}

/// The fixed set of lock classes held by one execution context. A context is
/// deliberately not tied to a thread object: interrupt nesting can use a
/// separate context while the interrupted thread's context remains frozen.
public struct KernelLockOrderContext: ~Copyable {
  public static let maximumHeldLocks = 64

  private var classes = InlineArray<64, UInt64>(repeating: 0)
  public private(set) var count = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  @_semantics("tarwin.context.any")
  public var isFull: Bool { count == Self.maximumHeldLocks }

  @_semantics("tarwin.context.any")
  public func heldClass(at index: Int) -> UInt64? {
    guard index >= 0, index < count else { return nil }
    return classes[index]
  }

  @_semantics("tarwin.context.any")
  public func contains(_ classID: UInt64) -> Bool {
    guard classID != 0 else { return false }
    for index in 0..<count where classes[index] == classID { return true }
    return false
  }

  @discardableResult
  @_semantics("tarwin.context.any")
  mutating func push(_ classID: UInt64) -> Bool {
    guard classID != 0, count < Self.maximumHeldLocks else { return false }
    classes[count] = classID
    count += 1
    return true
  }

  @discardableResult
  @_semantics("tarwin.context.any")
  mutating func remove(_ classID: UInt64) -> Bool {
    guard classID != 0 else { return false }
    for index in 0..<count where classes[index] == classID {
      var shift = index
      while shift + 1 < count {
        classes[shift] = classes[shift + 1]
        shift += 1
      }
      classes[count - 1] = 0
      count -= 1
      return true
    }
    return false
  }
}

/// Fixed-storage lock-order graph. The graph is monotone for the lifetime of
/// a boot: removing a lock from a context never removes an edge. That is the
/// required witness behavior, because an edge records an order that has been
/// observed and therefore can participate in a future deadlock cycle.
public struct KernelLockOrderDomain: ~Copyable {
  public static let maximumClasses = 256
  private static let wordsPerRow = maximumClasses / 64
  private static let matrixWords = maximumClasses * wordsPerRow

  private var classIDs = InlineArray<256, UInt64>(repeating: 0)
  private var matrix = InlineArray<1024, UInt64>(repeating: 0)
  public private(set) var classCount = 0
  public private(set) var edgeCount = 0

  @_semantics("tarwin.context.any")
  public init() {
    precondition(Self.matrixWords == 1_024, "lock-order matrix storage mismatch")
  }

  /// Return the interned index for a nonzero class identity.
  @_semantics("tarwin.context.any")
  public func classIndex(_ classID: UInt64) -> Int? {
    guard classID != 0 else { return nil }
    for index in 0..<classCount where classIDs[index] == classID { return index }
    return nil
  }

  /// Intern a lock class explicitly. Registration is idempotent; nil means
  /// the identity is invalid or the fixed table is full.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func registerClass(_ classID: UInt64) -> Int? {
    guard classID != 0 else { return nil }
    if let existing = classIndex(classID) { return existing }
    guard classCount < Self.maximumClasses else { return nil }
    let index = classCount
    classIDs[index] = classID
    classCount += 1
    return index
  }

  @_semantics("tarwin.context.any")
  private func matrixBit(row: Int, column: Int) -> Bool {
    let word = row * Self.wordsPerRow + column / 64
    return matrix[word] & (UInt64(1) << UInt64(column & 63)) != 0
  }

  @_semantics("tarwin.context.any")
  private mutating func setMatrixBit(row: Int, column: Int) -> Bool {
    let word = row * Self.wordsPerRow + column / 64
    let bit = UInt64(1) << UInt64(column & 63)
    let old = matrix[word]
    matrix[word] = old | bit
    return old & bit == 0
  }

  /// Whether an observed order edge exists. Both classes must be interned;
  /// unknown identities produce nil rather than a meaningless negative.
  @_semantics("tarwin.context.any")
  public func hasEdge(outer: UInt64, inner: UInt64) -> Bool? {
    guard let outerIndex = classIndex(outer), let innerIndex = classIndex(inner)
    else { return nil }
    return matrixBit(row: outerIndex, column: innerIndex)
  }

  @_semantics("tarwin.context.any")
  private func reaches(from source: Int, to target: Int) -> Bool {
    if source == target { return true }
    var reachable = InlineArray<4, UInt64>(repeating: 0)
    var queue = InlineArray<256, UInt8>(repeating: 0)
    reachable[source / 64] |= UInt64(1) << UInt64(source & 63)
    queue[0] = UInt8(source)
    var head = 0
    var tail = 1

    // A class enters the queue exactly once, when its reachable bit is first
    // set. Expanding it scans four matrix words, so even a full 256-class
    // debug graph is a bounded 1,024-word walk rather than a rescan of the
    // whole matrix once per reached class.
    while head < tail {
      let node = Int(queue[head])
      head += 1
      let row = node * Self.wordsPerRow
      for word in 0..<Self.wordsPerRow {
        var pending = matrix[row + word] & ~reachable[word]
        while pending != 0 {
          let bitInWord = pending.trailingZeroBitCount
          let bit = UInt64(1) << UInt64(bitInWord)
          let reached = word * 64 + bitInWord
          if reached == target { return true }
          reachable[word] |= bit
          queue[tail] = UInt8(reached)
          tail += 1
          pending ^= bit
        }
      }
    }
    return false
  }

  /// Validate and record one acquisition. The caller must invoke this before
  /// waiting in the primitive; a failure must panic in a debug image rather
  /// than enter the lock. On success every currently held class has an edge
  /// to `classID`, duplicate edges are coalesced, and the class is present in
  /// the context exactly once.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func acquire(
    _ classID: UInt64, context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    guard classID != 0 else { return .invalidClass }
    guard !context.isFull else { return .contextFull }
    guard !context.contains(classID) else { return .selfNesting }

    var heldIndexes = InlineArray<64, Int>(repeating: 0)
    for position in 0..<context.count {
      guard let held = context.heldClass(at: position), let index = classIndex(held)
      else { return .foreignContext }
      heldIndexes[position] = index
    }

    let existingIndex = classIndex(classID)
    if let newIndex = existingIndex {
      for position in 0..<context.count {
        if reaches(from: newIndex, to: heldIndexes[position]) { return .cycle }
      }
    }

    guard let newIndex = existingIndex ?? registerClass(classID) else {
      return .classTableFull
    }

    var inserted = 0
    for position in 0..<context.count {
      if setMatrixBit(row: heldIndexes[position], column: newIndex) { inserted += 1 }
    }
    edgeCount += inserted

    // Capacity and absence were validated before any graph mutation, so this
    // fixed-store push cannot fail here.
    _ = context.push(classID)
    return nil
  }

  /// Remove one held class after its primitive has been released. Out-of-order
  /// release is legal for the held set; the already observed order edges stay
  /// in the graph either way.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func release(
    _ classID: UInt64, context: inout KernelLockOrderContext
  ) -> KernelLockOrderFailure? {
    guard classID != 0 else { return .invalidClass }
    guard classIndex(classID) != nil else { return .foreignContext }
    guard context.remove(classID) else { return .notHeld }
    return nil
  }
}
