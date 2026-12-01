import TarwinSched
import XCTest

private final class BenchmarkMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64) {}
  func restoreUserFPForKernel(thread: UInt64) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class SchedulerPerformanceTests: XCTestCase {
  /// Full resident-set EEVDF rotation. BootstrapCPU deliberately caps one
  /// logical CPU at 64 threads, so this is the scheduler's largest per-CPU
  /// selection problem rather than a reduced test shape.
  func testEEVDFDispatchBenchmarkAtFullResidentSet() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: BenchmarkMachine())
    for id in UInt64(1)...UInt64(64) {
      XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      XCTAssertNotNil(heart.wake(id, now: 0))
    }
    XCTAssertEqual(heart.running, 1)

    var now = UInt64(1_000)
    measure {
      for _ in 0..<1_024 {
        now += 1_000
        _ = heart.dispatch(now: now, yield: true)
      }
    }
  }

  /// A deep donation chain is the scheduler's worst propagation shape. The
  /// reverse owner index must scale with the chain being examined, not with a
  /// full-table scan for every step of that chain.
  func testWaitPropagationDeepChainBenchmark() {
    let depth = 768
    var slots = [WaitPropagationSlot](repeating: WaitPropagationSlot(), count: depth)
    slots.withUnsafeMutableBufferPointer { storage in
      let propagation = WaitPropagation(storage: storage)
      for waiter in UInt64(1)...UInt64(depth) {
        // Put the highest class at the far end of the chain. An early exit
        // at the maximum class remains correct, but cannot shorten this
        // worst-case measurement before every edge has been examined.
        let edgeClass = waiter == 1 ? SchedClass.interactive
          : waiter == UInt64(depth) ? SchedClass.background : SchedClass.normal
        XCTAssertNotNil(propagation.begin(
          .mutex, waiter: waiter, owner: waiter + 1,
          waiterClass: edgeClass, ownerClass: SchedClass.background))
      }
      var observed = SchedClass.background
      measure {
        for _ in 0..<128 {
          observed = propagation.propagatedClass(
            for: UInt64(depth + 1), baseClass: SchedClass.background)
        }
      }
      XCTAssertEqual(observed, SchedClass.interactive)
    }
  }
}
