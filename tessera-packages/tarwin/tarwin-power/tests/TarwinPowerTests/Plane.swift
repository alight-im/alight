import XCTest

@testable import TarwinPower

private func withPowerPlane<Result>(
  _ nodes: Int, _ edges: [PowerEdge],
  _ body: (
    UnsafeBufferPointer<PowerEdge>, UnsafeMutableBufferPointer<Int>,
    UnsafeMutableBufferPointer<Int>
  ) throws -> Result
) rethrows -> Result {
  let edgeCopy = edges
  var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: nodes, edges: edges.count)!)
  var order = [Int](repeating: 0, count: nodes)
  return try edgeCopy.withUnsafeBufferPointer { edgeBuffer in
    try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      try order.withUnsafeMutableBufferPointer { orderBuffer in
        try body(edgeBuffer, scratchBuffer, orderBuffer)
      }
    }
  }
}

final class PlaneTests: XCTestCase {
  func testCycleOrUnknownProviderSuspendsNothing() {
    let cycle = [PowerEdge(dependent: 0, provider: 1), PowerEdge(dependent: 1, provider: 0)]
    withPowerPlane(2, cycle) { edges, scratch, order in
      XCTAssertFalse(planSuspend(2, edges, scratch: scratch, into: order))
    }
    withPowerPlane(1, cycle) { edges, scratch, order in
      XCTAssertFalse(planSuspend(1, edges, scratch: scratch, into: order))
    }
    XCTAssertNil(suspendScratchCount(nodes: -1, edges: 0))
    XCTAssertNil(suspendScratchCount(nodes: .max, edges: 2))
  }

  func testFailedSuspendRollsBackAndRetryResumesProvidersFirst() {
    let edges = [PowerEdge(dependent: 2, provider: 1), PowerEdge(dependent: 1, provider: 0)]
    withPowerPlane(3, edges) { edgeBuffer, scratch, orderBuffer in
      XCTAssertTrue(planSuspend(3, edgeBuffer, scratch: scratch, into: orderBuffer))
      var s = SleepTransaction(order: UnsafeBufferPointer(orderBuffer))
      var log: Int = 0
      let sleep: (Int) -> Bool = { n in
        log = log * 10 + n + 1
        return n != 0
      }
      XCTAssertTrue(!s.quiesce(sleep, { return false }, { n in return false }))
      XCTAssertTrue(s.asleep == 2 && log == 321)
      XCTAssertTrue(
        s.restore({ n in
          log = log * 10 + n + 1
          return true
        }))
      XCTAssertTrue(s.asleep == 0 && log == 32123)
    }
  }

  func testAccountsFractionalCpuSlicesAndHottestZone() {
    var energy = ProcessEnergy()
    for _ in 0..<10 { energy.addCpu(100_000_000, 1) }
    XCTAssertTrue(energy.microjoules == 1 && energy.fraction == 0)
    energy.addDevice(8)
    XCTAssertTrue(energy.microjoules == 9)
    energy.addCpu(0xffff_ffff_ffff_ffff, 0xffff_ffff)
    XCTAssertTrue(energy.microjoules == 0xffff_ffff_ffff_ffff)
    let zones = [
      ThermalZone(millidegrees: 70, fair: 50, serious: 60, critical: 80),
      ThermalZone(millidegrees: 50, fair: 50, serious: 60, critical: 80),
    ]
    XCTAssertTrue(thermalBand(zones) == ThermalBand.serious)
  }
}
