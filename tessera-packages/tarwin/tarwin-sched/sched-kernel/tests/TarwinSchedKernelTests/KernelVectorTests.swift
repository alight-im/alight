import Synchronization
import TarwinSched
import TarwinSchedKernel
import XCTest

final class KernelVectorTests: XCTestCase {
  /// Section 12.10 rule 3: the kernel trap entry reaches the running
  /// thread's run queue exactly once for a first use, keeps the unit in its
  /// mask afterwards, refuses a unit the machine does not have without
  /// marking it used, and never enables one for a thread that is not
  /// running here.
  func testFirstUseTrapReachesTheRunningThreadsMask() {
    let world = HostWorld(cpus: 2)
    world.setEnabledVectorUnits(ExtendedVectorUnit.sve.bit)
    let outcomes = Mutex<[SchedulerExtendedVectorTrap]>([])
    world.boot { world in
      let scheduler = world.scheduler!
      var seen: [SchedulerExtendedVectorTrap] = []
      seen.append(scheduler.extendedVectorFirstUse(.sve, thread: 1))
      seen.append(scheduler.extendedVectorFirstUse(.sve, thread: 1))
      seen.append(scheduler.extendedVectorFirstUse(.sme, thread: 1))
      seen.append(scheduler.extendedVectorFirstUse(.sme, thread: 1))
      seen.append(scheduler.extendedVectorFirstUse(.sve, thread: 2))
      outcomes.withLock { $0 = seen }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(
      outcomes.withLock { $0 },
      [.enabled, .alreadyEnabled, .refused, .refused, .notRunning])
    let calls = world.vectorEnableCalls
    XCTAssertEqual(calls.count, 3)
    XCTAssertEqual(calls.map(\.unit), [.sve, .sme, .sme])
    XCTAssertEqual(calls.map(\.thread), [1, 1, 1])
    XCTAssertEqual(calls.map(\.mask), [
      ExtendedVectorUnit.sve.bit,
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.sme.bit,
      ExtendedVectorUnit.sve.bit | ExtendedVectorUnit.sme.bit,
    ])
  }
}
