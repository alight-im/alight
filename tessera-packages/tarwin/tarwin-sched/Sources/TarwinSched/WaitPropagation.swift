/// Channels through which a waiting thread lends its QoS to the work owner.
public enum WaitPropagationChannel {
  case ipc, mutex, waitOnAddress, portCompletion
}

/// Caller-pinned edge storage. The kernel sizes it from the maximum number
/// of threads and keeps it in non-paged memory; WaitPropagation does not own
/// or resize it. Every thread can be in only one wait at a time, so at most
/// one active edge has a given waiter.
public struct WaitPropagationSlot {
  fileprivate var waiter: UInt64 = 0
  fileprivate var owner: UInt64 = 0
  fileprivate var waiterClass: UInt8 = 0
  fileprivate var channel = WaitPropagationChannel.ipc
  fileprivate var active = false
  // Exact-match hash links. While a slot is free, waiterNext is the free-list
  // link; activation replaces it with the waiter-bucket link.
  fileprivate var waiterNext = -1
  fileprivate var ownerNext = -1
  fileprivate var activePrevious = -1
  fileprivate var activeNext = -1
  // Reverse-search scratch. These fields are always clear outside one
  // propagatedClass query; the owning scheduler lock serializes queries with
  // edge mutation, so the query can use the fixed edge records themselves as
  // its bounded queue instead of allocating or scanning the whole table.
  fileprivate var queued = false
  fileprivate var queueNext = -1
  // Forward mutation-cascade scratch. It is independent of the reverse-query
  // scratch because a cascade recomputes reverse reachability while it walks
  // the affected owner chain. reverseVisitedNext links every edge marked for
  // one cascade so cleanup never scans unrelated storage.
  fileprivate var forwardQueued = false
  fileprivate var forwardNext = -1
  fileprivate var reverseVisitedNext = -1

  public init() {}
}

/// Propagation graph over caller-pinned slots and exact-match hash indexes.
///
/// The waiter index gives wait begin/end and reclassification a direct edge
/// lookup, while the owner index lets reverse donation visit only edges that
/// can reach the queried thread. Kernel-owned thread identifiers are mixed
/// before bucket selection, so sequential IDs do not cluster. Both index
/// arrays are caller-pinned, non-paged memory. For the index's constant-time
/// contract each array must have a power-of-two count at least as large as the
/// edge capacity; invalid or undersized index storage fails insertion closed
/// rather than degrading into a full-table scan.
///
/// Object owners install and remove edges while holding the scheduler
/// propagation lock. The storage must outlive this value and must not be
/// shared with another graph. The two index arrays must not alias each other.
public struct WaitPropagation: ~Copyable {
  private let edges: UnsafeMutableBufferPointer<WaitPropagationSlot>
  private let waiterBuckets: UnsafeMutableBufferPointer<Int>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let indexesUsable: Bool
  private var liveEdgeCount = 0
  private var freeHead = -1
  private var activeHead = -1

  @unsafe public init(
    storage: UnsafeMutableBufferPointer<WaitPropagationSlot>,
    waiterIndex: UnsafeMutableBufferPointer<Int>,
    ownerIndex: UnsafeMutableBufferPointer<Int>
  ) {
    edges = storage
    waiterBuckets = waiterIndex
    ownerBuckets = ownerIndex
    indexesUsable = Self.powerOfTwo(waiterIndex.count)
      && Self.powerOfTwo(ownerIndex.count)
      && waiterIndex.count >= storage.count
      && ownerIndex.count >= storage.count
      && !storage.isEmpty

    for i in waiterIndex.indices { waiterIndex[i] = -1 }
    for i in ownerIndex.indices { ownerIndex[i] = -1 }
    for i in storage.indices {
      storage[i] = WaitPropagationSlot()
      storage[i].waiterNext = i + 1 == storage.count ? -1 : i + 1
    }
    if !storage.isEmpty { freeHead = 0 }
  }

  private static func powerOfTwo(_ value: Int) -> Bool {
    value > 0 && (value & (value - 1)) == 0
  }

  private static func mixed(_ value: UInt64) -> UInt64 {
    mixedKernelThreadID(value)
  }

  private static func bucket(for id: UInt64, count: Int) -> Int {
    Int(mixed(id) & UInt64(count - 1))
  }

  private func valid(_ qos: UInt8) -> Bool {
    (SchedClass.background...SchedClass.interactive).contains(qos)
  }

  private func waiterSlot(_ waiter: UInt64) -> Int? {
    guard indexesUsable else { return nil }
    var index = waiterBuckets[Self.bucket(for: waiter, count: waiterBuckets.count)]
    while index != -1 {
      if edges[index].active && edges[index].waiter == waiter { return index }
      index = edges[index].waiterNext
    }
    return nil
  }

  private mutating func unlinkWaiterIndex(_ index: Int, waiter: UInt64) {
    let bucket = Self.bucket(for: waiter, count: waiterBuckets.count)
    var previous = -1
    var current = waiterBuckets[bucket]
    while current != -1 {
      if current == index {
        if previous == -1 {
          waiterBuckets[bucket] = edges[current].waiterNext
        } else {
          edges[previous].waiterNext = edges[current].waiterNext
        }
        return
      }
      previous = current
      current = edges[current].waiterNext
    }
  }

  private mutating func unlinkOwnerIndex(_ index: Int, owner: UInt64) {
    let bucket = Self.bucket(for: owner, count: ownerBuckets.count)
    var previous = -1
    var current = ownerBuckets[bucket]
    while current != -1 {
      if current == index {
        if previous == -1 {
          ownerBuckets[bucket] = edges[current].ownerNext
        } else {
          edges[previous].ownerNext = edges[current].ownerNext
        }
        return
      }
      previous = current
      current = edges[current].ownerNext
    }
  }

  private mutating func linkActive(_ index: Int) {
    edges[index].activePrevious = -1
    edges[index].activeNext = activeHead
    if activeHead != -1 { edges[activeHead].activePrevious = index }
    activeHead = index
  }

  private mutating func unlinkActive(_ index: Int) {
    let previous = edges[index].activePrevious
    let next = edges[index].activeNext
    if previous == -1 {
      activeHead = next
    } else {
      edges[previous].activeNext = next
    }
    if next != -1 { edges[next].activePrevious = previous }
  }

  private mutating func removeEdge(at index: Int) {
    let waiter = edges[index].waiter
    let owner = edges[index].owner
    unlinkActive(index)
    unlinkWaiterIndex(index, waiter: waiter)
    unlinkOwnerIndex(index, owner: owner)
    edges[index] = WaitPropagationSlot()
    edges[index].waiterNext = freeHead
    freeHead = index
    liveEdgeCount -= 1
  }

  private mutating func insert(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64,
    waiterClass: UInt8
  ) -> Bool {
    guard freeHead != -1 else { return false }
    let index = freeHead
    freeHead = edges[index].waiterNext

    edges[index] = WaitPropagationSlot()
    edges[index].waiter = waiter
    edges[index].owner = owner
    edges[index].waiterClass = waiterClass
    edges[index].channel = channel
    edges[index].active = true

    let waiterBucket = Self.bucket(for: waiter, count: waiterBuckets.count)
    edges[index].waiterNext = waiterBuckets[waiterBucket]
    waiterBuckets[waiterBucket] = index

    let ownerBucket = Self.bucket(for: owner, count: ownerBuckets.count)
    edges[index].ownerNext = ownerBuckets[ownerBucket]
    ownerBuckets[ownerBucket] = index

    linkActive(index)
    liveEdgeCount += 1
    return true
  }

  /// Add or refresh the waiter's single wait edge and return the owner's
  /// immediately propagated class. Deadline donation uses the synchronous-IPC
  /// scheduling context instead; this graph propagates QoS classes only.
  public mutating func begin(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64,
    waiterClass: UInt8, ownerClass: UInt8
  ) -> UInt8? {
    guard indexesUsable, waiter != 0, owner != 0, waiter != owner,
      valid(waiterClass), valid(ownerClass)
    else { return nil }
    if let existing = waiterSlot(waiter) {
      removeEdge(at: existing)
    } else if liveEdgeCount == edges.count {
      return nil
    }
    guard insert(channel, waiter: waiter, owner: owner, waiterClass: waiterClass)
    else { return nil }
    return propagatedClass(for: owner, baseClass: ownerClass)
  }

  /// Update the class carried by one active wait edge when the waiting thread
  /// is reclassified. The edge identity and channel do not change, so all
  /// transitive owners observe the new donated class on their next query.
  @discardableResult
  public func reclassify(waiter: UInt64, to qos: UInt8) -> Bool {
    guard waiter != 0, valid(qos), let index = waiterSlot(waiter) else { return false }
    edges[index].waiterClass = qos
    return true
  }

  /// Walk the forward owner chain beginning at the first affected owner,
  /// visiting each distinct owner at most once. Forward edges are marked
  /// independently of reverse-reachability scratch, so the body may use the
  /// reverse index. The chain is deterministic because a waiter has at most
  /// one edge; cycle detection therefore needs no allocation or node table.
  /// An owner whose outgoing edge is already marked has already been emitted.
  private func forEachForwardOwner(from firstOwner: UInt64, _ body: (UInt64) -> Bool) {
    var current = firstOwner
    var cleanupHead = -1
    var first = true
    while true {
      if first {
        first = false
        if !body(current) { break }
      }
      guard let index = waiterSlot(current), !edges[index].forwardQueued else { break }
      edges[index].forwardQueued = true
      edges[index].forwardNext = cleanupHead
      cleanupHead = index

      let owner = edges[index].owner
      var alreadyVisited = false
      if let ownerEdge = waiterSlot(owner), edges[ownerEdge].forwardQueued {
        alreadyVisited = true
      }
      if !alreadyVisited, !body(owner) { break }
      current = owner
    }

    var cleanup = cleanupHead
    while cleanup != -1 {
      let next = edges[cleanup].forwardNext
      edges[cleanup].forwardQueued = false
      edges[cleanup].forwardNext = -1
      cleanup = next
    }
  }

  /// Add every active edge owned by `node` to the reverse-flood queue. This
  /// is a type method rather than a nested function so Embedded Swift never
  /// needs a heap-allocated capture context for the queue state.
  private func enqueueReverseEdges(
    of node: UInt64, reverseHead: inout Int, reverseTail: inout Int,
    reverseVisitedHead: inout Int
  ) {
    var index = ownerBuckets[Self.bucket(for: node, count: ownerBuckets.count)]
    while index != -1 {
      let next = edges[index].ownerNext
      if edges[index].owner == node, edges[index].active, !edges[index].queued {
        edges[index].queued = true
        edges[index].reverseVisitedNext = reverseVisitedHead
        reverseVisitedHead = index
        edges[index].queueNext = -1
        if reverseTail == -1 {
          reverseHead = index
        } else {
          edges[reverseTail].queueNext = index
        }
        reverseTail = index
      }
      index = next
    }
  }

  /// Drain the reverse-flood queue until its fan-in is exhausted or the
  /// monotone maximum reaches UserInteractive. All state is passed explicitly
  /// for the same no-capture reason as enqueueReverseEdges.
  private func drainReverseEdges(
    reverseHead: inout Int, reverseTail: inout Int,
    reverseVisitedHead: inout Int, upstreamMaximum: inout UInt8
  ) {
    while reverseHead != -1 {
      let edgeIndex = reverseHead
      reverseHead = edges[edgeIndex].queueNext
      if reverseHead == -1 { reverseTail = -1 }
      let edge = edges[edgeIndex]
      if edge.waiterClass > upstreamMaximum { upstreamMaximum = edge.waiterClass }
      if upstreamMaximum == SchedClass.interactive {
        // UserInteractive is the highest class this graph can donate. Once
        // it reaches the monotone cascade maximum, further fan-in cannot
        // change any downstream result. Already marked edges remain linked
        // through reverseVisitedNext and are cleaned by the caller.
        reverseHead = -1
        reverseTail = -1
        break
      }
      enqueueReverseEdges(
        of: edge.waiter, reverseHead: &reverseHead, reverseTail: &reverseTail,
        reverseVisitedHead: &reverseVisitedHead)
    }
  }

  /// Visit every owner whose donated class can change after a wait edge is
  /// begun, ended or reclassified, passing that owner's complete propagated
  /// class. `firstOwner` is the owner endpoint of the changed edge; using the
  /// owner rather than the waiter keeps edge removal cascadeable after the
  /// edge itself has disappeared. The walk follows the deterministic forward
  /// owner chain and includes cycles exactly once. For every owner it
  /// incrementally floods the reverse edge cone: upstream donations are
  /// monotone along the forward chain, so each fan-in edge reaching the
  /// cascade is examined at most once rather than once per owner; flooding
  /// stops early when the monotone maximum reaches UserInteractive, after
  /// which no donation can change a downstream result. `baseClass` must
  /// return the owner's un-donated base scheduling class and must be consistent
  /// for the whole composition-lock operation. Every owner is validated before
  /// `body` applies the first update; false means validation failed or `body`
  /// stopped the cascade. The body may update scheduler queues but must not
  /// mutate this graph.
  @discardableResult
  public func forEachPropagationUpdate(
    from firstOwner: UInt64,
    baseClass: (UInt64) -> UInt8?,
    body: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard indexesUsable, firstOwner != 0 else { return false }

    var inputsValid = true
    forEachForwardOwner(from: firstOwner) { owner in
      guard let base = baseClass(owner), valid(base) else {
        inputsValid = false
        return false
      }
      return true
    }
    guard inputsValid else { return false }

    var reverseHead = -1
    var reverseTail = -1
    var reverseVisitedHead = -1
    var upstreamMaximum = UInt8(0)

    var complete = true
    forEachForwardOwner(from: firstOwner) { owner in
      if upstreamMaximum < SchedClass.interactive {
        enqueueReverseEdges(
          of: owner, reverseHead: &reverseHead, reverseTail: &reverseTail,
          reverseVisitedHead: &reverseVisitedHead)
        drainReverseEdges(
          reverseHead: &reverseHead, reverseTail: &reverseTail,
          reverseVisitedHead: &reverseVisitedHead, upstreamMaximum: &upstreamMaximum)
      }
      guard let base = baseClass(owner) else {
        complete = false
        return false
      }
      let propagated = max(base, upstreamMaximum)
      if !body(owner, propagated) {
        complete = false
        return false
      }
      return true
    }

    var cleanup = reverseVisitedHead
    while cleanup != -1 {
      let next = edges[cleanup].reverseVisitedNext
      edges[cleanup].queued = false
      edges[cleanup].queueNext = -1
      edges[cleanup].reverseVisitedNext = -1
      cleanup = next
    }
    return complete
  }

  /// Visit the waiter endpoint of every live edge exactly once. Edge order is
  /// the graph's internal active-list order; it carries no scheduling meaning
  /// and must not be treated as a mutable snapshot.
  public func forEachActiveWaiter(_ body: (UInt64) -> Void) {
    var index = activeHead
    while index != -1 {
      body(edges[index].waiter)
      index = edges[index].activeNext
    }
  }

  public mutating func end(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64
  ) -> Bool {
    guard let index = waiterSlot(waiter),
      edges[index].owner == owner,
      edges[index].channel == channel
    else { return false }
    removeEdge(at: index)
    return true
  }

  /// Highest class reaching `thread` through waits, including transitive
  /// chains. A lower-priority waiter never lowers the owner's base class.
  /// The walk is a reverse flood from the queried owner over the exact-match
  /// owner index. Edges already in the flood stay marked until cleanup,
  /// making both diamond-shaped fan-in and cycles bounded without recursion
  /// or a heap allocation. Cleanup follows the exact queue chain and therefore
  /// costs no full-table pass even when only a small wait chain reaches this
  /// thread.
  public func propagatedClass(for thread: UInt64, baseClass: UInt8) -> UInt8 {
    guard indexesUsable, thread != 0, valid(baseClass), liveEdgeCount != 0
    else { return baseClass }
    var result = baseClass
    var head = -1
    var tail = -1

    func enqueueReverseEdges(of node: UInt64) {
      var index = ownerBuckets[Self.bucket(for: node, count: ownerBuckets.count)]
      while index != -1 {
        let next = edges[index].ownerNext
        if edges[index].owner == node && edges[index].active && !edges[index].queued {
          edges[index].queued = true
          edges[index].queueNext = -1
          if tail == -1 {
            head = index
          } else {
            edges[tail].queueNext = index
          }
          tail = index
        }
        index = next
      }
    }

    enqueueReverseEdges(of: thread)
    let cleanupHead = head
    var pop = head
    while pop != -1 {
      let edgeIndex = pop
      let edge = edges[edgeIndex]
      pop = edge.queueNext
      if edge.waiterClass > result { result = edge.waiterClass }
      if result == SchedClass.interactive { break }
      enqueueReverseEdges(of: edge.waiter)
      // Appending the waiter's inbound edges updates this edge's queueNext
      // when it was the tail. The copy above was made before that append, so
      // re-read the linkage before deciding that the flood is finished.
      if pop == -1 { pop = edges[edgeIndex].queueNext }
    }

    var cleanup = cleanupHead
    while cleanup != -1 {
      let next = edges[cleanup].queueNext
      edges[cleanup].queued = false
      edges[cleanup].queueNext = -1
      cleanup = next
    }
    return result
  }
}
