@testable import TarwinObject
import XCTest

@testable import TarwinTaskLifecycle

final class LifecyclePolicyProjectionTests: XCTestCase {
  private func withProjection<Result>(
    capacity: Int, _ body: (inout LifecyclePolicyProjection) throws -> Result
  ) rethrows -> Result {
    let records = UnsafeMutableBufferPointer<LifecyclePolicyProjectionRecord>.allocate(
      capacity: capacity)
    records.initialize(repeating: LifecyclePolicyProjectionRecord())
    defer {
      records.deinitialize()
      records.deallocate()
    }
    var projection = LifecyclePolicyProjection(records: records)!
    return try body(&projection)
  }

  private func policy(_ value: UInt8, frozen: Bool = false) -> LifecycleProcessPolicy {
    LifecycleProcessPolicy(
      ioRank: value, cpuShare: UInt32(value) * 17, maxQos: value / 2, frozen: frozen)
  }

  func testApplyLookupUpdateAndRemoveAreExactLevelState() {
    withProjection(capacity: 4) { projection in
      projection.apply(policy(3), process: 44)
      XCTAssertEqual(projection.processCount, 1)
      XCTAssertEqual(projection.policy(forProcess: 44), policy(3))

      projection.apply(policy(5, frozen: true), process: 44)
      XCTAssertEqual(projection.processCount, 1)
      XCTAssertEqual(projection.policy(forProcess: 44), policy(5, frozen: true))

      projection.apply(policy(2), process: 45)
      projection.remove(process: 44)
      projection.remove(process: 44)
      XCTAssertNil(projection.policy(forProcess: 44))
      XCTAssertEqual(projection.policy(forProcess: 45), policy(2))
      XCTAssertEqual(projection.processCount, 1)
      XCTAssertFalse(projection.didOverflow)
    }
  }

  func testTerminalJobStandingProjectsAsTerminating() {
    let standing = ProcessStanding(
      gate: .terminate, jetsamBand: 2, ioRank: 3, cpuShare: 4, maxQos: 5, footprint: 6)
    let policy = LifecycleProcessPolicy(standing: standing)
    XCTAssertTrue(policy.terminating)
    XCTAssertFalse(policy.frozen)
  }

  func testRealtimeLimitProjectsFromStanding() {
    let standing = ProcessStanding(
      gate: .run, jetsamBand: 2, ioRank: 3, cpuShare: 4,
      realtimeLimitPpb: 250_000_000, maxQos: 5, footprint: 6)
    let tightened = ProcessStanding(
      gate: standing.gate, jetsamBand: standing.jetsamBand, ioRank: standing.ioRank,
      cpuShare: standing.cpuShare, realtimeLimitPpb: 125_000_000,
      maxQos: standing.maxQos, footprint: standing.footprint)
    let application = LifecycleStandingApplication(
      process: 99, previous: standing, current: tightened,
      memoryMarkApplied: true, pressureBandApplied: true)
    XCTAssertTrue(application.schedulingOrIOChanged)
    withProjection(capacity: 1) { projection in
      projection.apply(LifecycleProcessPolicy(standing: tightened), process: 99)
      XCTAssertEqual(projection.policy(forProcess: 99)?.realtimeLimitPpb, 125_000_000)
    }
  }

  func testCapacityOverflowDoesNotDisplaceExistingProcesses() {
    withProjection(capacity: 2) { projection in
      projection.apply(policy(1), process: 10)
      projection.apply(policy(2), process: 20)
      projection.apply(policy(3), process: 30)
      XCTAssertTrue(projection.didOverflow)
      XCTAssertEqual(projection.policy(forProcess: 10), policy(1))
      XCTAssertEqual(projection.policy(forProcess: 20), policy(2))
      XCTAssertNil(projection.policy(forProcess: 30))

      projection.remove(process: 10)
      projection.apply(policy(4), process: 30)
      XCTAssertEqual(projection.policy(forProcess: 30), policy(4))
    }
  }

  func testLookupBenchmarkWithLargeUnrelatedPopulation() {
    withProjection(capacity: 16_384) { projection in
      for index in 0..<16_384 {
        projection.apply(policy(UInt8(index % 61)), process: UInt64(0x30_0000 + index * 131))
      }
      var keys: [UInt64] = []
      for index in 0..<1_024 {
        let slot = (index * 16 + 3) % 16_384
        keys.append(UInt64(0x30_0000 + slot * 131))
      }
      measureKernelOperations {
        var sum: UInt8 = 0
        for key in keys { sum &+= projection.policy(forProcess: key)?.ioRank ?? 0 }
        XCTAssertNotEqual(sum, UInt8.max)
      }
    }
  }
}
