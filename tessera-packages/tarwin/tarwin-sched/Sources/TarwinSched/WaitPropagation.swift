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

  public init() {}
}

/// Propagation graph over caller-pinned slots. Queries are read-only,
/// allocation-free and cycle-safe; object owners install and remove edges
/// while holding the scheduler propagation lock. The storage must outlive
/// this value and must not be shared with another graph.
public struct WaitPropagation: ~Copyable {
  private let edges: UnsafeMutableBufferPointer<WaitPropagationSlot>

  @unsafe public init(storage: UnsafeMutableBufferPointer<WaitPropagationSlot>) {
    for i in storage.indices { storage[i] = WaitPropagationSlot() }
    edges = storage
  }

  private func valid(_ qos: UInt8) -> Bool {
    (SchedClass.background...SchedClass.interactive).contains(qos)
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
    for i in edges.indices where edges[i].active && edges[i].waiter == waiter {
      edges[i] = WaitPropagationSlot()
      edges[i].waiter = waiter
      edges[i].owner = owner
      edges[i].waiterClass = waiterClass
      edges[i].channel = channel
      edges[i].active = true
      return propagatedClass(for: owner, baseClass: ownerClass)
    }
    for i in edges.indices where !edges[i].active {
      edges[i].waiter = waiter
      edges[i].owner = owner
      edges[i].waiterClass = waiterClass
      edges[i].channel = channel
      edges[i].active = true
      return propagatedClass(for: owner, baseClass: ownerClass)
    }
    return nil
  }

  /// Update the class carried by one active wait edge when the waiting thread
  /// is reclassified. The edge identity and channel do not change, so all
  /// transitive owners observe the new donated class on their next query.
  @discardableResult
  public func reclassify(waiter: UInt64, to qos: UInt8) -> Bool {
    guard waiter != 0, valid(qos) else { return false }
    for i in edges.indices where edges[i].active && edges[i].waiter == waiter {
      edges[i].waiterClass = qos
      return true
    }
    return false
  }

  /// Visit the waiter endpoint of every live edge exactly once. This is an
  /// allocation-free audit/composition view; edge order is the fixed storage
  /// order and carries no scheduling meaning.
  public func forEachActiveWaiter(_ body: (UInt64) -> Void) {
    for i in edges.indices where edges[i].active {
      body(edges[i].waiter)
    }
  }

  public func end(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64
  ) -> Bool {
    for i in edges.indices where edges[i].active && edges[i].waiter == waiter
      && edges[i].owner == owner && edges[i].channel == channel
    {
      edges[i] = WaitPropagationSlot()
      return true
    }
    return false
  }

  /// Highest class reaching `thread` through waits, including transitive
  /// chains. A lower-priority waiter never lowers the owner's base class.
  /// Exhaustive source walks avoid recursion and extra storage; a walk stops
  /// after one step per slot, so a cycle cannot make it unbounded.
  public func propagatedClass(for thread: UInt64, baseClass: UInt8) -> UInt8 {
    guard thread != 0, valid(baseClass) else { return baseClass }
    var result = baseClass
    for source in edges.indices where edges[source].active {
      var node = edges[source].owner
      var steps = 0
      var reaches = node == thread
      while !reaches && steps < edges.count {
        steps += 1
        var next: UInt64?
        for i in edges.indices where edges[i].active && edges[i].waiter == node {
          next = edges[i].owner
          break
        }
        guard let owner = next else { break }
        if owner == thread { reaches = true }
        node = owner
      }
      if reaches, edges[source].waiterClass > result {
        result = edges[source].waiterClass
      }
    }
    return result
  }
}
