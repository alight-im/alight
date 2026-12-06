import Dispatch
import TarwinIPCChannels
import TarwinSched
import XCTest

/// Scale evidence for the fixed completion-lending table. The populations
/// below keep unrelated operations, waiters and propagation edges live while
/// equal begin/end or block/unblock batches repeat beside them; growth in
/// those batches is the cost leak the intrusive indexes exist to prevent.
final class PortCompletionWaitIsolatedBenchmarkTests: XCTestCase {
  private enum Mode { case work, wait }

  private func measure(_ mode: Mode, population: Int) -> Double? {
    let spare = 8
    let workSlots = UnsafeMutableBufferPointer<PortCompletionWorkSlot>.allocate(
      capacity: population + spare)
    let waiterSlots = UnsafeMutableBufferPointer<PortCompletionWaiterSlot>.allocate(
      capacity: population + spare)
    let portSlots = UnsafeMutableBufferPointer<PortCompletionPortSlot>.allocate(capacity: 4)
    let edgeSlots = UnsafeMutableBufferPointer<WaitPropagationSlot>.allocate(
      capacity: population + spare)
    var buckets = 1
    while buckets < population + spare { buckets <<= 1 }
    let waiterIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: buckets)
    let ownerIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: buckets)
    workSlots.initialize(repeating: PortCompletionWorkSlot())
    waiterSlots.initialize(repeating: PortCompletionWaiterSlot())
    portSlots.initialize(repeating: PortCompletionPortSlot())
    defer {
      workSlots.deinitialize()
      workSlots.deallocate()
      waiterSlots.deinitialize()
      waiterSlots.deallocate()
      portSlots.deinitialize()
      portSlots.deallocate()
      edgeSlots.deinitialize()
      edgeSlots.deallocate()
      waiterIndex.deinitialize()
      waiterIndex.deallocate()
      ownerIndex.deinitialize()
      ownerIndex.deallocate()
    }
    var graph = WaitPropagation(
      storage: edgeSlots, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
    guard var waits = PortCompletionWaits(
      works: workSlots, waiters: waiterSlots, ports: portSlots)
    else { return nil }
    let baseClass: (UInt64) -> UInt8? = { _ in SchedClass.interactive }
    let apply: (UInt64, UInt8) -> Bool = { _, _ in true }

    // Paired population: every live waiter lends to one operation. Owners
    // are unrelated, so propagation does not form a chain whose legitimate
    // depth would dominate the table cost being measured.
    for index in 0..<population {
      let owner = UInt64(20_000 + index)
      guard
        waits.beginWork(
          port: 7, source: UInt64(10_000 + index), operation: 1, owner: owner,
          graph: &graph, baseClass: baseClass, apply: apply) == .done,
        waits.block(
          port: 7, waiter: UInt64(30_000 + index), graph: &graph,
          baseClass: baseClass, apply: apply) == .done
      else { return nil }
    }

    let batches = 12
    let rounds = 2_000
    var times: [UInt64] = []
    var accepted: UInt64 = 0
    for _ in 0..<batches {
      let start = DispatchTime.now().uptimeNanoseconds
      for round in 0..<rounds {
        switch mode {
        case .work:
          let operation = UInt64(100_000 + round)
          if waits.beginWork(
            port: 7, source: 90_000, operation: operation, owner: 91_000,
            graph: &graph, baseClass: baseClass, apply: apply) == .done,
            waits.endWork(
              port: 7, source: 90_000, operation: operation, graph: &graph,
              baseClass: baseClass, apply: apply) == .done
          { accepted &+= 1 }
        case .wait:
          if waits.block(
            port: 7, waiter: 92_000, graph: &graph, baseClass: baseClass, apply: apply) == .done,
            waits.unblock(
              waiter: 92_000, graph: &graph, baseClass: baseClass, apply: apply) == .done
          { accepted &+= 1 }
        }
      }
      times.append(DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertEqual(accepted, UInt64(batches * rounds))
    guard let ends = steadyEnds(times) else { return nil }
    // The fastest early and late batches must agree before either population
    // is compared; otherwise host noise, not table state, is the difference.
    XCTAssertLessThanOrEqual(ends.last, max(ends.first * 4, 2_000))
    return Double(min(ends.first, ends.last)) / Double(rounds)
  }

  func testWorkBeginAndEndCostDoesNotGrowWithPairedLendingPopulation() {
    guard let small = measure(.work, population: 8),
      let large = measure(.work, population: 512)
    else { return XCTFail("benchmark table setup failed") }
    print("PortCompletionWaits begin+end: \(small) ns beside 8 pairs, \(large) ns beside 512")
    XCTAssertLessThan(large, max(small * 4, 2_000))
  }

  func testWaitBlockAndUnblockCostDoesNotGrowWithPairedLendingPopulation() {
    guard let small = measure(.wait, population: 8),
      let large = measure(.wait, population: 512)
    else { return XCTFail("benchmark table setup failed") }
    print("PortCompletionWaits block+unblock: \(small) ns beside 8 pairs, \(large) ns beside 512")
    XCTAssertLessThan(large, max(small * 4, 2_000))
  }
}
