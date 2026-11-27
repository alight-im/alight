/// Channels through which a waiting thread lends its QoS to the work owner.
public enum WaitPropagationChannel {
  case ipc, mutex, waitOnAddress, portCompletion
}

/// Fixed-capacity propagation graph owned by the kernel wait objects. Edges
/// point from waiter to owner. Queries are read-only, bounded and cycle-safe;
/// object owners install and remove their edges while holding the scheduler
/// propagation lock.
public struct WaitPropagation: ~Copyable {
  private struct Edge {
    var waiter: UInt64 = 0
    var owner: UInt64 = 0
    var waiterClass: UInt8 = 0
    var channel = WaitPropagationChannel.ipc
    var active = false
  }

  private var edges = InlineArray<32, Edge>(repeating: Edge())

  public init() {}

  private func valid(_ qos: UInt8) -> Bool {
    (SchedClass.background...SchedClass.interactive).contains(qos)
  }

  /// Add or refresh one wait edge and return the owner's immediately
  /// propagated class. Deadline donation uses the synchronous-IPC scheduling
  /// context instead; this graph propagates QoS classes only.
  public mutating func begin(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64,
    waiterClass: UInt8, ownerClass: UInt8
  ) -> UInt8? {
    guard waiter != 0, owner != 0, waiter != owner, valid(waiterClass), valid(ownerClass)
    else { return nil }
    var free: Int?
    for i in edges.indices {
      if edges[i].active, edges[i].waiter == waiter, edges[i].owner == owner,
        edges[i].channel == channel
      {
        edges[i].waiterClass = waiterClass
        return propagatedClass(for: owner, baseClass: ownerClass)
      }
      if !edges[i].active, free == nil { free = i }
    }
    guard let i = free else { return nil }
    edges[i] = Edge(
      waiter: waiter, owner: owner, waiterClass: waiterClass, channel: channel, active: true)
    return propagatedClass(for: owner, baseClass: ownerClass)
  }

  public mutating func end(
    _ channel: WaitPropagationChannel, waiter: UInt64, owner: UInt64
  ) -> Bool {
    for i in edges.indices where edges[i].active && edges[i].waiter == waiter
      && edges[i].owner == owner && edges[i].channel == channel
    {
      edges[i] = Edge()
      return true
    }
    return false
  }

  /// Highest class reaching `thread` through waits, including transitive
  /// chains. A lower-priority waiter never lowers the owner's base class.
  public func propagatedClass(for thread: UInt64, baseClass: UInt8) -> UInt8 {
    guard thread != 0, valid(baseClass) else { return baseClass }
    var visited: UInt64 = 0
    return propagate(to: thread, base: baseClass, visited: &visited)
  }

  private func propagate(to thread: UInt64, base: UInt8, visited: inout UInt64) -> UInt8 {
    var result = base
    for i in edges.indices where edges[i].active && edges[i].owner == thread {
      let bit = UInt64(1) << UInt64(i)
      if visited & bit != 0 { continue }
      visited |= bit
      let inherited = propagate(to: edges[i].waiter, base: edges[i].waiterClass, visited: &visited)
      if inherited > result { result = inherited }
    }
    return result
  }
}
