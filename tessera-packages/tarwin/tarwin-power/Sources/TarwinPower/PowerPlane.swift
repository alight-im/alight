public struct PowerEdge: Equatable {
  public let dependent: Int
  public let provider: Int

  public init(dependent: Int, provider: Int) {
    self.dependent = dependent
    self.provider = provider
  }
}

/// Int scratch words required to validate a power plane: two per node plus
/// one per edge. The caller owns and pins that scratch and the order output;
/// validation itself never allocates.
public func suspendScratchCount(nodes: Int, edges: Int) -> Int? {
  guard nodes >= 0, edges >= 0 else { return nil }
  let (doubleNodes, nodeOverflow) = nodes.multipliedReportingOverflow(by: 2)
  let (total, edgeOverflow) = doubleNodes.addingReportingOverflow(edges)
  return nodeOverflow || edgeOverflow ? nil : total
}

/// Produce a topological order of dependents before providers in `order`.
/// Refuse a broken power plane before suspending even the first device. The
/// scratch layout is counts[node], first[node], then next[edge]; all three are
/// implementation details and may be reused after validation. Linear time and
/// fixed caller-supplied storage.
public func planSuspend(
  _ nodes: Int,
  _ edges: UnsafeBufferPointer<PowerEdge>,
  scratch: UnsafeMutableBufferPointer<Int>,
  into order: UnsafeMutableBufferPointer<Int>
) -> Bool {
  guard nodes >= 0, order.count >= nodes,
    let needed = suspendScratchCount(nodes: nodes, edges: edges.count),
    scratch.count >= needed
  else { return false }
  for node in 0..<nodes {
    scratch[node] = 0 // dependents still outstanding
    scratch[nodes + node] = -1 // first outgoing dependency edge
  }
  for i in 0..<edges.count {
    let edge = edges[i]
    guard edge.provider >= 0, edge.dependent >= 0,
      edge.provider < nodes, edge.dependent < nodes
    else { return false }
    let (dependents, overflow) = scratch[edge.provider].addingReportingOverflow(1)
    guard !overflow else { return false }
    scratch[edge.provider] = dependents
    scratch[2 * nodes + i] = scratch[nodes + edge.dependent]
    scratch[nodes + edge.dependent] = i
  }
  var produced = 0
  for node in 0..<nodes where scratch[node] == 0 {
    order[produced] = node
    produced += 1
  }
  var at = 0
  while at < produced {
    var edge = scratch[nodes + order[at]]
    while edge >= 0 {
      let provider = edges[edge].provider
      scratch[provider] -= 1
      if scratch[provider] == 0 {
        order[produced] = provider
        produced += 1
      }
      edge = scratch[2 * nodes + edge]
    }
    at += 1
  }
  return produced == nodes
}

// The controller holds the power-plane generation and the pinned order
// storage fixed during a transaction. A failed transition leaves that device
// in its previous state. Resume stops on an unavailable provider, retaining
// the cursor for recovery.
public struct SleepTransaction: ~Copyable {
  public let order: UnsafeBufferPointer<Int>
  public internal(set) var asleep: Int = 0

  public init(order: UnsafeBufferPointer<Int>) {
    self.order = order
  }

  public mutating func quiesce(
    _ sleep: (Int) -> Bool, _ wakePending: () -> Bool, _ resume: (Int) -> Bool
  ) -> Bool {
    if asleep != 0 { return false }
    for node in order {
      if wakePending() || !sleep(node) {
        _ = restore(resume)
        return false
      }
      asleep += 1
    }
    if wakePending() {
      _ = restore(resume)
      return false
    }
    return true
  }

  public mutating func restore(_ resume: (Int) -> Bool) -> Bool {
    while asleep > 0 {
      if !resume(order[asleep - 1]) { return false }
      asleep -= 1
    }
    return true
  }
}
