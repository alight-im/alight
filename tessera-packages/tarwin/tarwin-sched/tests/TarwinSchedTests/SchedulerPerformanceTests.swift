import TarwinSched
import XCTest

private final class BenchmarkMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64) {}
  func restoreUserFPForKernel(thread: UInt64) {}
  func enterIdle() {}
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
}
