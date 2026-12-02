import XCTest

@testable import TarwinPanic

final class WatchdogTests: XCTestCase {
  final class Log {
    var started: [UInt64] = []
    var services = 0
    var stops = 0
    var refuseStart = false
    var refuseService = false
    var refuseStop = false
    var maximum: UInt64 = .max
  }
  struct Hardware: PlatformWatchdog {
    let log: Log
    var maximumTimeoutNanoseconds: UInt64 { log.maximum }
    mutating func start(timeoutNanoseconds: UInt64) -> Bool {
      guard !log.refuseStart else { return false }
      log.started.append(timeoutNanoseconds)
      return true
    }
    mutating func service() -> Bool {
      guard !log.refuseService else { return false }
      log.services += 1
      return true
    }
    mutating func stop() -> Bool {
      guard !log.refuseStop else { return false }
      log.stops += 1
      return true
    }
  }

  private let state: UnsafeMutablePointer<PanicState> = {
    let pointer = UnsafeMutablePointer<PanicState>.allocate(capacity: 1)
    pointer.initialize(to: PanicState())
    return pointer
  }()

  private func servicer(_ log: Log) -> WatchdogServicer<Hardware> {
    WatchdogServicer(hardware: Hardware(log: log))!
  }

  func testArmingStartsTheHardwareWithThePolicysTimeout() {
    let log = Log()
    var dog = servicer(log)
    XCTAssertFalse(dog.isArmed)
    XCTAssertNil(dog.nextServiceTime)
    XCTAssertTrue(dog.arm(now: 100, dispatches: 0))
    XCTAssertEqual(log.started, [dog.policy.timeoutNanoseconds])
    XCTAssertTrue(dog.isArmed)
    XCTAssertFalse(dog.arm(now: 100, dispatches: 0), "armed once")
    XCTAssertEqual(log.started.count, 1)
  }

  func testServicedWhenDueAndTheSchedulerMadeProgress() {
    let log = Log()
    var dog = servicer(log)
    let interval = dog.policy.serviceIntervalNanoseconds
    XCTAssertTrue(dog.arm(now: 0, dispatches: 10))
    XCTAssertEqual(dog.service(now: interval - 1, dispatches: 11, panic: state.pointee), .notDue)
    XCTAssertEqual(log.services, 0)
    XCTAssertEqual(dog.service(now: interval, dispatches: 11, panic: state.pointee), .serviced)
    XCTAssertEqual(log.services, 1)
    XCTAssertEqual(dog.nextServiceTime, interval * 2)
  }

  func testAKernelThatStopsSchedulingIsLeftToBeReset() {
    let log = Log()
    var dog = servicer(log)
    let interval = dog.policy.serviceIntervalNanoseconds
    XCTAssertTrue(dog.arm(now: 0, dispatches: 10))
    // Time passes, timer interrupts fire, but no scheduling decision completes.
    for step in 1...20 as ClosedRange<UInt64> {
      XCTAssertEqual(
        dog.service(now: interval * step, dispatches: 10, panic: state.pointee),
        .noSchedulingProgress)
    }
    XCTAssertEqual(log.services, 0)
    // Scheduling resumes: serviced again at once.
    XCTAssertEqual(
      dog.service(now: interval * 21, dispatches: 12, panic: state.pointee), .serviced)
  }

  func testNotServicedOnceTheKernelHasPanicked() {
    let machine = Machine(cpus: 1)
    let log = Log()
    var dog = servicer(log)
    XCTAssertTrue(dog.arm(now: 0, dispatches: 0))
    _ = machine.panic(.assertion(cpu: 0, pc: 1, site: 1), on: 0)
    XCTAssertEqual(
      dog.service(
        now: dog.policy.serviceIntervalNanoseconds, dispatches: 5, panic: machine.state.pointee),
      .inactive)
    XCTAssertEqual(log.services, 0)
  }

  func testAHardwareRefusalIsReported() {
    let log = Log()
    var dog = servicer(log)
    log.refuseStart = true
    XCTAssertFalse(dog.arm(now: 0, dispatches: 0))
    XCTAssertFalse(dog.isArmed)
    XCTAssertEqual(dog.service(now: 1 << 40, dispatches: 9, panic: state.pointee), .inactive)
    log.refuseStart = false
    XCTAssertTrue(dog.arm(now: 0, dispatches: 0))
    log.refuseService = true
    XCTAssertEqual(
      dog.service(now: dog.policy.serviceIntervalNanoseconds, dispatches: 9, panic: state.pointee),
      .failed)
    // Not recorded as serviced: the next call tries again.
    log.refuseService = false
    XCTAssertEqual(
      dog.service(now: dog.policy.serviceIntervalNanoseconds, dispatches: 9, panic: state.pointee),
      .serviced)
  }

  func testSuspendStopsTheCountdownAndResumeRestartsIt() {
    let log = Log()
    var dog = servicer(log)
    let interval = dog.policy.serviceIntervalNanoseconds
    XCTAssertTrue(dog.arm(now: 0, dispatches: 0))
    XCTAssertTrue(dog.suspend())
    XCTAssertEqual(log.stops, 1)
    XCTAssertFalse(dog.isArmed)
    XCTAssertEqual(dog.service(now: interval, dispatches: 3, panic: state.pointee), .inactive)
    let wake = interval * 1_000
    XCTAssertTrue(dog.resume(now: wake, dispatches: 3))
    XCTAssertEqual(log.started.count, 2)
    XCTAssertEqual(dog.service(now: wake + 1, dispatches: 4, panic: state.pointee), .notDue)
    XCTAssertEqual(dog.service(now: wake + interval, dispatches: 4, panic: state.pointee), .serviced)
  }

  func testAWatchdogThatCannotBeStoppedKeepsBeingServiced() {
    let log = Log()
    log.refuseStop = true
    var dog = servicer(log)
    XCTAssertTrue(dog.arm(now: 0, dispatches: 0))
    XCTAssertFalse(dog.suspend(), "the system must not suspend past the timeout")
    XCTAssertTrue(dog.isArmed)
    XCTAssertEqual(
      dog.service(now: dog.policy.serviceIntervalNanoseconds, dispatches: 1, panic: state.pointee),
      .serviced)
  }

  func testTheTimeoutMustOutlastTheLockupDetectors() {
    // A lockup has to panic and leave its record before the hardware resets.
    let lockups = LockupThresholds.specified
    XCTAssertNil(
      WatchdogPolicy(
        timeoutNanoseconds: lockups.hardNanoseconds, serviceIntervalNanoseconds: 1,
        lockups: lockups))
    XCTAssertNotNil(
      WatchdogPolicy(
        timeoutNanoseconds: lockups.hardNanoseconds + 1, serviceIntervalNanoseconds: 1,
        lockups: lockups))
    // One late service must not reset a healthy kernel.
    XCTAssertNil(
      WatchdogPolicy(
        timeoutNanoseconds: lockups.hardNanoseconds * 2,
        serviceIntervalNanoseconds: lockups.hardNanoseconds + 1, lockups: lockups))
    XCTAssertNil(
      WatchdogPolicy(
        timeoutNanoseconds: lockups.hardNanoseconds * 2, serviceIntervalNanoseconds: 0,
        lockups: lockups))
    let standard = WatchdogPolicy.standard
    XCTAssertEqual(
      WatchdogPolicy(
        timeoutNanoseconds: standard.timeoutNanoseconds,
        serviceIntervalNanoseconds: standard.serviceIntervalNanoseconds), standard,
      "the train's policy satisfies its own rules")
  }

  func testHardwareThatCannotCountThePolicysTimeoutIsRefused() {
    let log = Log()
    log.maximum = WatchdogPolicy.standard.timeoutNanoseconds - 1
    XCTAssertTrue(WatchdogServicer(hardware: Hardware(log: log)) == nil)
    log.maximum += 1
    XCTAssertTrue(WatchdogServicer(hardware: Hardware(log: log)) != nil)
  }
}
