@testable import TarwinSched

func waitPropagationIndexCapacity(_ edgeCapacity: Int) -> Int {
  var result = 1
  while result < edgeCapacity { result <<= 1 }
  return result
}

/// Keeps the edge and index buffers alive for exactly one graph operation
/// group. This mirrors the kernel contract: the object owner pins all three
/// arrays before installing the propagation graph.
func withWaitPropagation<Result>(
  capacity: Int,
  _ body: (inout WaitPropagation) throws -> Result
) rethrows -> Result {
  var slots = [WaitPropagationSlot](repeating: WaitPropagationSlot(), count: capacity)
  let indexCapacity = waitPropagationIndexCapacity(capacity)
  var waiterIndex = [Int](repeating: -1, count: indexCapacity)
  var ownerIndex = [Int](repeating: -1, count: indexCapacity)
  return try slots.withUnsafeMutableBufferPointer { storage in
    try waiterIndex.withUnsafeMutableBufferPointer { waiterBuckets in
      try ownerIndex.withUnsafeMutableBufferPointer { ownerBuckets in
        var propagation = WaitPropagation(
          storage: storage, waiterIndex: waiterBuckets, ownerIndex: ownerBuckets)
        return try body(&propagation)
      }
    }
  }
}
