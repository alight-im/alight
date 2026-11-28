import TarwinSync

public enum LockOrderWitnessResult: Equatable {
  /// A cycle witness was written to the caller's path storage. `nodes` is the
  /// number of path entries written. The path starts with the held class,
  /// continues with the refused acquiring class, follows recorded edges, and
  /// ends with the held class again; therefore a self-cycle is two entries.
  case witness(nodes: Int)
  /// No recorded path leads from the acquiring class back to the held class.
  /// A genuine validator refusal should never produce this answer; it means
  /// the graph was inspected for a pair that was not a refusal witness.
  case noRecordedPath
  case invalid
  case insufficientStorage
}

public struct LockOrderDepthReport: Equatable, Sendable {
  public let classCount: Int
  public let edgeCount: Int
  /// Length in classes of the longest recorded acyclic acquisition chain.
  /// This is a conservative capacity bound: no simultaneous nesting can be
  /// deeper than the longest order chain, although edges recorded by separate
  /// contexts do not prove that their whole chain was ever held at once.
  public let chainNodes: Int
  /// Number of classes written to the optional chain path storage, zero when
  /// no path storage was supplied.
  public let chainPathNodes: Int

  @_semantics("tarwin.context.any")
  public init(classCount: Int, edgeCount: Int, chainNodes: Int, chainPathNodes: Int) {
    self.classCount = classCount
    self.edgeCount = edgeCount
    self.chainNodes = chainNodes
    self.chainPathNodes = chainPathNodes
  }
}

public enum LockOrderDepthResult: Equatable {
  case acyclic(LockOrderDepthReport)
  /// Kahn ordering could not consume these classes because they are on or
  /// downstream of a recorded cycle. A correct `LockOrderValidator` never
  /// admits such a graph; this result is for forensic analysis after memory
  /// corruption or direct matrix manipulation in a test.
  case cyclic(unprocessedClasses: Int)
  case invalid
  case insufficientStorage
}

/// Depth and witness analysis over the public edge surface of a debug image's
/// `LockOrderValidator`.
///
/// The validator itself is deliberately small on the hot path: one matrix cell
/// read for a known order and one private stack write. This module supplies
/// the expensive explanations only when a debug image needs them — after a
/// `TARWIN-P0004` refusal, in a lock-order diagnostic, or when sizing the
/// held-stack depth limit. Both algorithms are iterative and fixed-storage.
/// Neither allocates, recurses, nor takes the validator's gate.
///
/// Edges are immutable once recorded, so a concurrent first-nesting insertion
/// cannot erase a witness these algorithms find. A depth analysis of a graph
/// still being populated is a snapshot of monotonic edges and may omit a later
/// chain; use it for diagnostics or at a quiescent debug checkpoint when an
/// exact high-water depth is required.

public struct LockOrderLiveDepthReport: Equatable, Sendable {
  public let contextCount: Int
  public let depthLimit: Int
  /// Deepest held-stack depth observed, zero when no context holds a class.
  public let maxDepth: Int
  /// First context at `maxDepth`, or -1 when every context is empty.
  public let deepestContext: Int
  /// Number of contexts whose held stack is exactly full. A nonzero value
  /// means the next classed acquisition there is refused as `.depthExceeded`
  /// even when the class order itself is valid.
  public let contextsAtLimit: Int
  public let totalHeld: UInt64

  @_semantics("tarwin.context.any")
  public init(
    contextCount: Int, depthLimit: Int, maxDepth: Int, deepestContext: Int,
    contextsAtLimit: Int, totalHeld: UInt64
  ) {
    self.contextCount = contextCount
    self.depthLimit = depthLimit
    self.maxDepth = maxDepth
    self.deepestContext = deepestContext
    self.contextsAtLimit = contextsAtLimit
    self.totalHeld = totalHeld
  }
}

public enum LockOrderLiveDepthAudit: Equatable {
  case report(LockOrderLiveDepthReport)
  case insufficientStorage
}

public enum LockOrderDepth {
  /// Reconstruct one shortest recorded cycle witness for the validator refusal
  /// "taking `acquiring` while `held` is innermost was refused". The attempted
  /// edge itself is the first transition of the output and is not required to
  /// have been recorded (a refused edge never is); every following transition
  /// is a recorded edge found by breadth-first search.
  ///
  /// `scratch` must hold at least `3 * classCount` UInt16 words: queue,
  /// visited marks and parent links. `path` must hold `classCount + 1` words,
  /// the maximum simple recorded path plus the repeated first class. Storage
  /// contents are completely rewritten before use.
  // Invariant: The caller promises both buffers are initialized, pinned for
  // the call and not touched concurrently; no pointer is retained.
  @_semantics("tarwin.context.any")
  public static func witnessCycle(
    validator: borrowing LockOrderValidator,
    held: Int,
    acquiring: Int,
    scratch: UnsafeMutableBufferPointer<UInt16>,
    path: UnsafeMutableBufferPointer<UInt16>
  ) -> LockOrderWitnessResult {
    let classCount = validator.classCount
    guard classCount > 0, classCount <= Int(UInt16.max),
      held >= 0, held < classCount, acquiring >= 0, acquiring < classCount
    else { return .invalid }
    guard scratch.count >= 3 &* classCount, path.count >= classCount &+ 1,
      let store = unsafe AdvancedPinnedSlab(scratch),
      let output = unsafe AdvancedPinnedSlab(path)
    else { return .insufficientStorage }

    let queueBase = 0
    let visitedBase = classCount
    let parentBase = 2 &* classCount
    for i in 0..<(3 &* classCount) { store[i] = 0 }

    if acquiring == held {
      output[0] = UInt16(truncatingIfNeeded: held)
      output[1] = UInt16(truncatingIfNeeded: held)
      return .witness(nodes: 2)
    }

    store[queueBase] = UInt16(truncatingIfNeeded: acquiring)
    store[visitedBase &+ acquiring] = 1
    store[parentBase &+ acquiring] = UInt16(truncatingIfNeeded: acquiring)
    var head = 0
    var tail = 1
    var found = false

    while head < tail, !found {
      let current = Int(store[queueBase &+ head])
      head &+= 1
      for next in 0..<classCount
      where validator.hasEdge(outer: current, nested: next)
        && store[visitedBase &+ next] == 0
      {
        store[visitedBase &+ next] = 1
        store[parentBase &+ next] = UInt16(truncatingIfNeeded: current)
        if next == held {
          found = true
          break
        }
        store[queueBase &+ tail] = UInt16(truncatingIfNeeded: next)
        tail &+= 1
      }
    }
    guard found else { return .noRecordedPath }

    // Reuse the BFS queue as reverse reconstruction storage. The path in a
    // simple graph of classCount nodes is at most classCount entries, so this
    // cannot overrun the queue region.
    var reverseCount = 0
    var current = held
    while true {
      store[queueBase &+ reverseCount] = UInt16(truncatingIfNeeded: current)
      reverseCount &+= 1
      if current == acquiring { break }
      current = Int(store[parentBase &+ current])
    }

    output[0] = UInt16(truncatingIfNeeded: held)
    for i in 0..<reverseCount {
      output[1 &+ i] = store[queueBase &+ reverseCount &- 1 &- i]
    }
    return .witness(nodes: reverseCount &+ 1)
  }

  /// Compute the longest acquisition chain implied by the recorded class
  /// graph. The algorithm is Kahn topological ordering over the dense matrix:
  /// O(classCount²) edge inspections, no recursion and no allocation. When
  /// `path` is non-nil it must have `classCount` entries and receives one
  /// longest chain in outer-to-inner acquisition order.
  ///
  /// The result is a conservative bound for a depth limit: no held stack can
  /// be longer than the longest directed chain in the order graph. It is not a
  /// proof that the chain was held simultaneously (separate contexts may have
  /// recorded its edges), and deep nesting is still a locking-design smell;
  /// the value exists so a debug image can size and explain validation depth
  /// from measured orders rather than an arbitrary small constant.
  // Invariant: The caller promises scratch and path are initialized, pinned
  // for the call and not touched concurrently; no pointer is retained.
  @_semantics("tarwin.context.any")
  public static func analyze(
    validator: borrowing LockOrderValidator,
    scratch: UnsafeMutableBufferPointer<UInt32>,
    path: UnsafeMutableBufferPointer<UInt16>?
  ) -> LockOrderDepthResult {
    let classCount = validator.classCount
    guard classCount > 0, classCount <= Int(UInt16.max) else { return .invalid }
    guard scratch.count >= 4 &* classCount,
      let store = unsafe AdvancedPinnedSlab(scratch)
    else { return .insufficientStorage }
    if let path = unsafe path, path.count < classCount { return .insufficientStorage }

    let degreeBase = 0
    let queueBase = classCount
    let lengthBase = 2 &* classCount
    let parentBase = 3 &* classCount
    for i in 0..<(4 &* classCount) { store[i] = 0 }

    var edgeCount = 0
    for outer in 0..<classCount {
      for nested in 0..<classCount where validator.hasEdge(outer: outer, nested: nested) {
        edgeCount &+= 1
        store[degreeBase &+ nested] &+= 1
      }
    }

    var head = 0
    var tail = 0
    for index in 0..<classCount {
      store[lengthBase &+ index] = 1
      store[parentBase &+ index] = UInt32(index)
      if store[degreeBase &+ index] == 0 {
        store[queueBase &+ tail] = UInt32(index)
        tail &+= 1
      }
    }

    var processed = 0
    var best = 0
    var bestLength: UInt32 = 0
    while head < tail {
      let outer = Int(store[queueBase &+ head])
      head &+= 1
      processed &+= 1
      if store[lengthBase &+ outer] > bestLength {
        bestLength = store[lengthBase &+ outer]
        best = outer
      }
      for nested in 0..<classCount where validator.hasEdge(outer: outer, nested: nested) {
        let candidate = store[lengthBase &+ outer] &+ 1
        if candidate > store[lengthBase &+ nested] {
          store[lengthBase &+ nested] = candidate
          store[parentBase &+ nested] = UInt32(outer)
        }
        store[degreeBase &+ nested] &-= 1
        if store[degreeBase &+ nested] == 0 {
          store[queueBase &+ tail] = UInt32(nested)
          tail &+= 1
        }
      }
    }

    guard processed == classCount else {
      return .cyclic(unprocessedClasses: classCount &- processed)
    }

    var written = 0
    if let pathBuffer = unsafe path, let output = unsafe AdvancedPinnedSlab(pathBuffer) {
      // Reuse the queue region for reverse reconstruction of one longest chain.
      var reverseCount = 0
      var current = best
      while true {
        store[queueBase &+ reverseCount] = UInt32(current)
        reverseCount &+= 1
        let parent = Int(store[parentBase &+ current])
        if parent == current { break }
        current = parent
      }
      for i in 0..<reverseCount {
        output[i] = UInt16(truncatingIfNeeded: store[queueBase &+ reverseCount &- 1 &- i])
      }
      written = reverseCount
    }

    return .acyclic(
      LockOrderDepthReport(
        classCount: classCount, edgeCount: edgeCount,
        chainNodes: Int(bestLength), chainPathNodes: written))
  }
  /// Audit the live held depth of every context at a stopped debug checkpoint
  /// (for example after the panic sequence has stopped the other CPUs, or in
  /// a test after all worker threads have joined). The validator's held
  /// stacks are deliberately unowned per-context storage: scanning them while
  /// another context enters or leaves a lock would be a data race, so this is
  /// not a concurrent hot-path sampler.
  ///
  /// When `depths` is supplied it must have one word per context and receives
  /// every context's depth in context order. The scan is O(contextCount),
  /// allocation-free and does not inspect the order matrix; its cost is the
  /// answer it returns rather than a scan of class pairs.
  // Invariant: The caller promises the optional buffer is initialized, pinned
  // for the call and not touched concurrently; no pointer is retained.
  @_semantics("tarwin.context.any")
  public static func auditHeldDepths(
    validator: borrowing LockOrderValidator,
    depths: UnsafeMutableBufferPointer<UInt16>?
  ) -> LockOrderLiveDepthAudit {
    if let depths = unsafe depths, depths.count < validator.contextCount {
      return .insufficientStorage
    }
    let output: AdvancedPinnedSlab<UInt16>?
    if let depths = unsafe depths {
      output = unsafe AdvancedPinnedSlab(depths)
    } else {
      output = nil
    }

    var maxDepth = 0
    var deepestContext = -1
    var atLimit = 0
    var total: UInt64 = 0
    for context in 0..<validator.contextCount {
      // Every context in the range is valid, so nil cannot occur here.
      let depth = validator.heldDepth(context: context) ?? 0
      if let output { output[context] = UInt16(truncatingIfNeeded: depth) }
      total &+= UInt64(depth)
      if depth > maxDepth {
        maxDepth = depth
        deepestContext = context
      }
      if depth == validator.depthLimit { atLimit &+= 1 }
    }
    return .report(
      LockOrderLiveDepthReport(
        contextCount: validator.contextCount, depthLimit: validator.depthLimit,
        maxDepth: maxDepth, deepestContext: deepestContext,
        contextsAtLimit: atLimit, totalHeld: total))
  }

}
