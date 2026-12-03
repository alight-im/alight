import XCTest

@testable import TarwinSched

/// Operations on one thread go to the CPU its owner names; no queue is
/// searched for the thread.
final class SMPResidentTests: XCTestCase {
  private func withLedger<Result>(
    clusters: Int, _ body: (inout DeadlineClusterLedger) -> Result
  ) -> Result {
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: clusters)
    return slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      for c in 0..<clusters {
        XCTAssertTrue(ledger.addCluster(UInt32(c), capacityPpb: 8_000_000_000))
      }
      return body(&ledger)
    }
  }

  func testAThreadIsUnknownOnACPUThatDoesNotHoldIt() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 1), SMPTopology(cluster: 0, energy: 1),
    ])
    XCTAssertTrue(fixture.heart(1).pointee.create(id: 9, qos: SchedClass.normal))
    withLedger(clusters: 1) { ledger in
      fixture.withCoordinator { coordinator in
        for wrong in [0, -1, 2] {
          XCTAssertEqual(
            coordinator.reclassify(
              thread: 9, resident: wrong, qos: SchedClass.background, now: 1, ledger: &ledger),
            .rejected(.unknownThread))
          XCTAssertEqual(
            coordinator.removeThread(9, resident: wrong, now: 1, ledger: &ledger),
            .rejected(.unknownThread))
        }
        XCTAssertNotEqual(fixture.heart(1).pointee.residence(of: 9), .absent)
        XCTAssertEqual(
          coordinator.removeThread(9, resident: 1, now: 2, ledger: &ledger),
          .removed(cpu: 1, transition: .remainedIdle))
        XCTAssertEqual(fixture.heart(1).pointee.residence(of: 9), .absent)
      }
    }
  }

  /// Mean cost of reclassifying one thread twice and of removing and
  /// recreating it, on the last CPU of the machine.
  private func mutationCost(cpus cpuCount: Int) -> Double {
    let fixture = SMPFixture((0..<cpuCount).map { SMPTopology(cluster: UInt32($0 / 8), energy: 1) })
    let far = cpuCount - 1
    let rounds = 200
    var best = Double.infinity
    withLedger(clusters: (cpuCount + 7) / 8) { ledger in
      fixture.withCoordinator { coordinator in
        XCTAssertTrue(fixture.heart(far).pointee.create(id: 7, qos: SchedClass.normal))
        var now: UInt64 = 1
        for _ in 0..<30 {
          let clock = ContinuousClock()
          let start = clock.now
          for _ in 0..<rounds {
            now += 1
            for qos in [SchedClass.background, SchedClass.normal] {
              guard
                case .reclassified = coordinator.reclassify(
                  thread: 7, resident: far, qos: qos, now: now, ledger: &ledger)
              else { return XCTFail("reclassify refused") }
            }
            guard case .removed = coordinator.removeThread(7, resident: far, now: now, ledger: &ledger)
            else { return XCTFail("remove refused") }
            XCTAssertTrue(fixture.heart(far).pointee.create(id: 7, qos: SchedClass.normal))
          }
          let elapsed = clock.now - start
          best = min(
            best,
            (Double(elapsed.components.seconds) * 1e9
              + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds))
        }
      }
    }
    return best
  }

  func testThreadMutationCostIsIndependentOfCPUCount() {
    let small = mutationCost(cpus: 16)
    let large = mutationCost(cpus: SchedulerSMPCoordinator<SMPMachine>.maximumCPUs)
    print("reclassify twice, remove and recreate: \(small) ns at 16 CPUs, \(large) ns at 4096")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}
