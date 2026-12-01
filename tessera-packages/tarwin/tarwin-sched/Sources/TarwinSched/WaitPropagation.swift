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
  // Reverse-search scratch. These fields are always clear outside one
  // propagatedClass query; the owning scheduler lock serializes queries with
  // edge mutation, so the query can use the fixed edge records themselves as
  // its bounded queue instead of allocating or scanning the whole table.
  fileprivate var queued = false
  fileprivate var queueNext = -1

  public init() {}
}

/// Propagation graph over caller-pinned slots. Active edges are compacted at
/// the front and sorted by owner, so reverse donation walks use binary search
/// and visit exactly the wait chain that can affect the queried thread. A
/// chain or cycle of k waiters costs O(k log n + k) queue/linkage work rather
/// than a full-table walk for every chain step; insertions and removals still
/// move fixed records in the caller-owned array to preserve that index order.
/// Object owners install and remove edges while holding the scheduler
/// propagation lock. The storage must outlive this value and must not be
/// shared with another graph.
public struct WaitPropagation: ~Copyable {
  private let edges: UnsafeMutableBufferPointer<WaitPropagationSlot>

  @unsafe public init(storage: UnsafeMutableBufferPointer<WaitPropagationSlot>) {
    for i in storage.indices { storage[i] = WaitPropagationSlot() }
    edges = storage
  }

  private func valid(_ qos: UInt8) -> Bool {
    (SchedClass.background...SchedClass.interactive).contains(qos)
  }

  /// Invariant: active records occupy [0, count), inactive records the tail.
  /// Binary search is valid only because every mutation restores compaction
  /// before releasing the record array.
  private func activeCount() -> Int {
    var low = 0
    var high = edges.count
    while low < high {
      let middle = (low + high) / 2
      if edges[middle].active { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func ownerLowerBound(_ owner: UInt64, count: Int) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if edges[middle].owner < owner { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func insertionIndex(owner: UInt64, waiter: UInt64, count: Int) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      let middleOwner = edges[middle].owner
      let before = middleOwner < owner
        || (middleOwner == owner && edges[middle].waiter < waiter)
      if before { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func activeIndexOfWaiter(_ waiter: UInt64, count: Int) -> Int? {
    for i in 0..<count where edges[i].waiter == waiter { return i }
    return nil
  }

  private func removeAt(_ index: Int, count: Int) {
    var i = index
    while i + 1 < count {
      edges[i] = edges[i + 1]
      i += 1
    }
    edges[count - 1] = WaitPropagationSlot()
  }

  private func insert(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64,
    waiterClass: UInt8, count: Int
  ) {
    let at = insertionIndex(owner: owner, waiter: waiter, count: count)
    var i = count
    while i > at {
      edges[i] = edges[i - 1]
      i -= 1
    }
    edges[i] = WaitPropagationSlot()
    edges[i].waiter = waiter
    edges[i].owner = owner
    edges[i].waiterClass = waiterClass
    edges[i].channel = channel
    edges[i].active = true
  }

  /// Add or refresh the waiter's single wait edge and return the owner's
  /// immediately propagated class. Deadline donation uses the synchronous-IPC
  /// scheduling context instead; this graph propagates QoS classes only.
  public func begin(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64,
    waiterClass: UInt8, ownerClass: UInt8
  ) -> UInt8? {
    guard waiter != 0, owner != 0, waiter != owner, valid(waiterClass), valid(ownerClass)
    else { return nil }
    var count = activeCount()
    if let existing = activeIndexOfWaiter(waiter, count: count) {
      removeAt(existing, count: count)
      count -= 1
    } else if count == edges.count {
      return nil
    }
    insert(channel, waiter: waiter, owner: owner, waiterClass: waiterClass, count: count)
    return propagatedClass(for: owner, baseClass: ownerClass)
  }

  /// Update the class carried by one active wait edge when the waiting thread
  /// is reclassified. The edge identity and channel do not change, so all
  /// transitive owners observe the new donated class on their next query.
  @discardableResult
  public func reclassify(waiter: UInt64, to qos: UInt8) -> Bool {
    guard waiter != 0, valid(qos) else { return false }
    let count = activeCount()
    for i in 0..<count where edges[i].waiter == waiter {
      edges[i].waiterClass = qos
      return true
    }
    return false
  }

  /// Visit the waiter endpoint of every live edge exactly once. Edge order is
  /// the owner-index order used by propagation queries; it carries no
  /// scheduling meaning and must not be treated as a mutable snapshot.
  public func forEachActiveWaiter(_ body: (UInt64) -> Void) {
    let count = activeCount()
    for i in 0..<count {
      body(edges[i].waiter)
    }
  }

  public func end(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64
  ) -> Bool {
    let count = activeCount()
    var i = ownerLowerBound(owner, count: count)
    while i < count && edges[i].owner == owner {
      if edges[i].waiter == waiter && edges[i].channel == channel {
        removeAt(i, count: count)
        return true
      }
      i += 1
    }
    return false
  }

  /// Highest class reaching `thread` through waits, including transitive
  /// chains. A lower-priority waiter never lowers the owner's base class.
  /// The walk is a reverse flood from the queried owner over the sorted owner
  /// index. Edges already in the flood stay marked until cleanup, making both
  /// diamond-shaped fan-in and cycles bounded without recursion or a heap
  /// allocation. Cleanup follows the exact queue chain and therefore costs no
  /// full-table pass even when only a small wait chain reaches this thread.
  public func propagatedClass(for thread: UInt64, baseClass: UInt8) -> UInt8 {
    guard thread != 0, valid(baseClass) else { return baseClass }
    let count = activeCount()
    guard count != 0 else { return baseClass }
    var result = baseClass
    var head = -1
    var tail = -1

    func enqueueReverseEdges(of node: UInt64) {
      var i = ownerLowerBound(node, count: count)
      while i < count && edges[i].owner == node {
        if !edges[i].queued {
          edges[i].queued = true
          edges[i].queueNext = -1
          if tail == -1 {
            head = i
          } else {
            edges[tail].queueNext = i
          }
          tail = i
        }
        i += 1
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
