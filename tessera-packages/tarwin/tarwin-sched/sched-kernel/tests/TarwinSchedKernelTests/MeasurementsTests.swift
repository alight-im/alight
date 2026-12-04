import Synchronization
import TarwinSched
import TarwinSchedKernel
import XCTest

private final class AggregateMeterStorage: @unchecked Sendable {
  private let words = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: SchedulerTargetMeter.storageWords)
  let meter: SchedulerTargetMeter

  init() {
    words.initialize(repeating: 0)
    meter = SchedulerTargetMeter(storage: words)!
  }

  deinit { words.deallocate() }
}

/// Section 12.11: a composition keeps one target meter on each processor,
/// and the scheduler reads the per-processor and whole-system figures without
/// copying the distributions through the kernel stack.
final class MeasurementsTests: XCTestCase {
  func testTargetReportsAreReadPerProcessorAndAggregated() {
    let world = HostWorld(cpus: 2)
    let unlocked = AggregateMeterStorage()
    let locked = AggregateMeterStorage()
    struct Seen {
      var measured = 0
      var measuredLocked = 0
      var cpu0: SchedulerTargetReport?
      var cpu1: SchedulerTargetReport?
      var invalid: SchedulerTargetReport?
      var lockedMatchesUnlocked = false
    }
    let result = Mutex<Seen?>(nil)

    world.boot { world in
      let scheduler = world.scheduler!
      var seen = Seen()
      seen.measured = scheduler.collectTargetMeasures(into: unlocked.meter)
      seen.cpu0 = scheduler.targetReport(on: 0)
      seen.cpu1 = scheduler.targetReport(on: 1)
      seen.invalid = scheduler.targetReport(on: world.cpus)

      let mask = scheduler.enter()
      seen.measuredLocked = scheduler.collectTargetMeasuresLocked(into: locked.meter)
      seen.lockedMatchesUnlocked =
        scheduler.targetReportLocked(on: 0) == seen.cpu0
        && locked.meter.report() == unlocked.meter.report()
      scheduler.leave(mask)

      result.withLock { $0 = seen }
      world.done.signal()
    }

    XCTAssertTrue(world.finish())
    guard let seen = result.withLock({ $0 }) else {
      XCTFail("the measurement thread did not run")
      return
    }
    XCTAssertEqual(seen.measured, 2)
    XCTAssertEqual(seen.measuredLocked, 2)
    guard let cpu0 = seen.cpu0, let cpu1 = seen.cpu1 else {
      XCTFail("a composed processor has no target report")
      return
    }
    XCTAssertNil(seen.invalid)

    // The boot thread is UserInteractive and its wake is measured before its
    // first instruction of test code. It starts on one of the processors.
    let wakeSamples = cpu0.interactiveWakeSamples + cpu1.interactiveWakeSamples
    XCTAssertGreaterThan(wakeSamples, 0)
    let aggregate = unlocked.meter.report()
    XCTAssertEqual(aggregate.interactiveWakeSamples, wakeSamples)
    XCTAssertEqual(
      aggregate.switchesWithinProcess,
      cpu0.switchesWithinProcess + cpu1.switchesWithinProcess)
    XCTAssertEqual(
      aggregate.switchesBetweenProcesses,
      cpu0.switchesBetweenProcesses + cpu1.switchesBetweenProcesses)
    XCTAssertTrue(seen.lockedMatchesUnlocked)
  }
}
