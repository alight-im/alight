import TarwinTime
import XCTest
@testable import TarwinSched

private final class RecordingIdleWakeHardware: SchedulerIdleWakeHardware {
  var now: UInt64 = 0
  var armed: (deadline: UInt64, cpu: Int)?
  var armCalls: [(deadline: UInt64, cpu: Int)] = []
  var cancelCalls = 0
  var refusesArms = false

  func armIdleWake(deadline: UInt64, target cpu: Int) -> Bool {
    guard !refusesArms else { return false }
    armed = (deadline, cpu)
    armCalls.append((deadline, cpu))
    return true
  }

  func cancelIdleWake() {
    armed = nil
    cancelCalls += 1
  }

  func idleWakeNow() -> UInt64 { now }
}

final class IdleWakeAlarmTests: XCTestCase {
  private func storage(
    cpuCount: Int
  ) -> (UnsafeMutableBufferPointer<UInt64>, UnsafeMutableBufferPointer<Int>, Int)? {
    guard let nodes = SchedulerIdleWakeMultiplexer<RecordingIdleWakeHardware>.storageNodes(
      cpuCount: cpuCount)
    else { return nil }
    let deadlines = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: nodes)
    let cpus = UnsafeMutableBufferPointer<Int>.allocate(capacity: nodes)
    return (deadlines, cpus, nodes)
  }

  private func deallocate(
    _ storage: (UnsafeMutableBufferPointer<UInt64>, UnsafeMutableBufferPointer<Int>, Int)?
  ) {
    storage?.0.deallocate()
    storage?.1.deallocate()
  }

  /// The multiplexer validates the complete fixed tree geometry at boot;
  /// malformed storage cannot become a partially correct alarm owner.
  func testStorageGeometryIsValidated() {
    XCTAssertNil(SchedulerIdleWakeMultiplexer<RecordingIdleWakeHardware>.storageNodes(cpuCount: 0))
    XCTAssertEqual(SchedulerIdleWakeMultiplexer<RecordingIdleWakeHardware>.storageNodes(cpuCount: 1), 2)
    XCTAssertEqual(SchedulerIdleWakeMultiplexer<RecordingIdleWakeHardware>.storageNodes(cpuCount: 4), 8)
    XCTAssertEqual(SchedulerIdleWakeMultiplexer<RecordingIdleWakeHardware>.storageNodes(cpuCount: 5), 16)

    guard let storage = storage(cpuCount: 1) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let shortDeadlines = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    defer { shortDeadlines.deallocate() }
    if let invalid = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 1, hardware: RecordingIdleWakeHardware(),
      deadlines: shortDeadlines, cpus: storage.1)
    {
      _ = invalid.earliestWake()
      XCTFail("short deadline storage was accepted")
    }
    guard
      let valid = unsafe SchedulerIdleWakeMultiplexer(
        cpuCount: 1, hardware: RecordingIdleWakeHardware(),
        deadlines: storage.0, cpus: storage.1)
    else { return XCTFail("valid fixed storage was refused") }
    XCTAssertNil(valid.earliestWake())
  }

  /// Registration programs exactly the earliest wake. A later registration
  /// does not steal the earlier alarm, while withdrawal retires the chain in
  /// deadline order and disarms only when no registered wake remains.
  func testMultiplexesTheOneAlarmInDeadlineOrder() {
    guard let storage = storage(cpuCount: 4) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 4, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 1_000))
    XCTAssertEqual(hardware.armed?.cpu, 0)
    XCTAssertEqual(hardware.armed?.deadline, 1_000)
    XCTAssertEqual(alarm.earliestWake()?.cpu, 0)

    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 500))
    XCTAssertEqual(hardware.armed?.cpu, 1)
    XCTAssertEqual(hardware.armed?.deadline, 500)
    XCTAssertEqual(hardware.armCalls.count, 2)

    XCTAssertTrue(alarm.enteringIdle(on: 2, wakeAt: 750))
    XCTAssertEqual(hardware.armed?.cpu, 1)
    XCTAssertEqual(hardware.armed?.deadline, 500)
    XCTAssertEqual(hardware.armCalls.count, 2, "a later wake must not steal the earlier alarm")
    XCTAssertEqual(alarm.earliestWake()?.cpu, 1)

    XCTAssertTrue(alarm.leftIdle(on: 1))
    XCTAssertEqual(hardware.armed?.cpu, 2)
    XCTAssertEqual(hardware.armed?.deadline, 750)
    XCTAssertEqual(hardware.armCalls.count, 3)

    XCTAssertTrue(alarm.leftIdle(on: 2))
    XCTAssertEqual(hardware.armed?.cpu, 0)
    XCTAssertEqual(hardware.armed?.deadline, 1_000)
    XCTAssertTrue(alarm.leftIdle(on: 0))
    XCTAssertNil(hardware.armed)
    XCTAssertEqual(hardware.cancelCalls, 1)
    XCTAssertNil(alarm.earliestWake())
  }

  /// A hardware alarm that has reached its instant remains owned by the CPU
  /// it must wake. Another CPU registering meanwhile cannot withdraw that
  /// evidence; the target's exit is what moves the alarm to the next wake.
  func testDueTargetIsNeverStolenByAnotherRegistration() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 1_000))
    hardware.now = 1_000
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 1_100))
    XCTAssertEqual(hardware.armed?.cpu, 0)
    XCTAssertEqual(hardware.armed?.deadline, 1_000)
    XCTAssertEqual(hardware.armCalls.count, 1)
    XCTAssertEqual(alarm.earliestWake()?.cpu, 0)

    XCTAssertTrue(alarm.leftIdle(on: 0))
    XCTAssertEqual(hardware.armed?.cpu, 1)
    XCTAssertEqual(hardware.armed?.deadline, 1_100)
    XCTAssertEqual(hardware.armCalls.count, 2)
  }

  /// Re-registration replaces exactly that CPU's leaf. Moving its wake
  /// earlier retargets the hardware; moving it later also reprograms, so the
  /// CPU is not woken at a stale earlier instant after every user of the
  /// old deadline has gone away.
  func testReregistrationReplacesTheCPUsOwnDeadline() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 800))
    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 900))
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 700))
    XCTAssertEqual(hardware.armed?.deadline, 700)
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 850))
    XCTAssertEqual(hardware.armed?.deadline, 850)
    XCTAssertEqual(hardware.armCalls.map(\.deadline), [800, 700, 850])
    XCTAssertEqual(alarm.earliestWake()?.deadline, 850)
  }

  /// A refused entry-side replacement does not poison the alarm chain. The
  /// hardware contract preserves the old target atomically and the refused
  /// registration is rolled back, so when the hardware accepts again the
  /// same registration can be retried exactly.
  func testEntryHardwareRefusalRollsBackAndCanBeRetried() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 1_000))
    hardware.refusesArms = true
    XCTAssertFalse(alarm.enteringIdle(on: 1, wakeAt: 500))
    XCTAssertFalse(alarm.hardwareFailed)
    XCTAssertEqual(alarm.earliestWake()?.cpu, 0)
    hardware.refusesArms = false
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 500))
    XCTAssertEqual(hardware.armed?.cpu, 1)
    XCTAssertEqual(hardware.armed?.deadline, 500)
  }

  /// A refused replacement on withdrawal is different: the withdrawing CPU
  /// really has left idle, so the old target no longer represents a live
  /// registration. That is exact hardware-divergence evidence and the
  /// multiplexer fails closed rather than pretending the remaining chain is
  /// covered.
  func testWithdrawalHardwareRefusalFailsClosed() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 500))
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 1_000))
    hardware.refusesArms = true
    XCTAssertFalse(alarm.leftIdle(on: 0))
    XCTAssertTrue(alarm.hardwareFailed)
    XCTAssertFalse(alarm.enteringIdle(on: 0, wakeAt: 100))
    hardware.refusesArms = false
    XCTAssertFalse(alarm.enteringIdle(on: 0, wakeAt: 100))
  }

  /// Invalid registrations and withdrawals carry no state: the sentinel is
  /// hardware's disarmed value, not a representable scheduler wake.
  func testInvalidInputDoesNotChangeTheAlarm() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let hardware = RecordingIdleWakeHardware()
    var alarm = unsafe SchedulerIdleWakeMultiplexer(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1)!

    XCTAssertFalse(alarm.enteringIdle(on: -1, wakeAt: 10))
    XCTAssertFalse(alarm.enteringIdle(on: 2, wakeAt: 10))
    XCTAssertFalse(alarm.enteringIdle(on: 0, wakeAt: .max))
    XCTAssertFalse(alarm.leftIdle(on: 2))
    XCTAssertNil(alarm.earliestWake())
    XCTAssertNil(hardware.armed)
    XCTAssertEqual(hardware.armCalls.count, 0)
  }
  /// The Monotonic adapter converts through the pinned clock epoch before
  /// registration, rounds up to the first counter tick not before the
  /// deadline, and fails closed when the instant cannot be represented in
  /// that epoch. The multiplexer below it still sees only exact compare
  /// values.
  func testMonotonicAdapterConvertsIntoTheCounterEpoch() {
    guard let storage = storage(cpuCount: 2) else { return XCTFail("valid storage was refused") }
    defer { deallocate(storage) }
    let clockStorage = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clockStorage.initialize(to: SystemClocks(frequency: 1_000_000, counter: 100)!)
    defer {
      clockStorage.deinitialize(count: 1)
      clockStorage.deallocate()
    }
    let hardware = RecordingIdleWakeHardware()
    hardware.now = 100
    var alarm = unsafe SchedulerMonotonicIdleWakeAlarm(
      cpuCount: 2, hardware: hardware, deadlines: storage.0, cpus: storage.1,
      clocks: UnsafePointer(clockStorage))!

    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 20_000))
    XCTAssertEqual(hardware.armed?.cpu, 0)
    XCTAssertEqual(hardware.armed?.deadline, 120)

    hardware.now = 110
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 11_500))
    XCTAssertEqual(hardware.armed?.cpu, 1)
    XCTAssertEqual(hardware.armed?.deadline, 112)

    XCTAssertTrue(clockStorage.pointee.suspend(counter: 110))
    XCTAssertFalse(alarm.enteringIdle(on: 0, wakeAt: 12_000))
    XCTAssertFalse(alarm.hardwareFailed)
    XCTAssertTrue(alarm.leftIdle(on: 1))
    XCTAssertEqual(hardware.armed?.cpu, 0)
    XCTAssertTrue(alarm.leftIdle(on: 0))
    XCTAssertNil(hardware.armed)
  }

}
