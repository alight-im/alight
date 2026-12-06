import Foundation
import XCTest

@testable import TarwinPanic
@testable import TarwinPanicEntry
@testable import TarwinWatchdogEntry
import TarwinEntryTestPlatform

// The entries, called through their linked symbols as the kernel's scheduler
// and interrupt paths call them.
@_extern(c, "tarwin_watchdog_cpu_online") func cpuOnlineEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_cpu_offline") func cpuOfflineEntry(_ cpu: UInt32)
@_extern(c, "tarwin_watchdog_cpu_enter_idle") func cpuEnterIdleEntry(_ cpu: UInt32)
@_extern(c, "tarwin_watchdog_cpu_exit_idle") func cpuExitIdleEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_note_scheduled") func noteScheduledEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_timer_interrupt")
func timerInterruptEntry(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer)
@_extern(c, "tarwin_watchdog_hard_source_arm") func hardSourceArmEntry(_ cpu: UInt32) -> Bool
@_extern(c, "tarwin_watchdog_hard_source_disarm") func hardSourceDisarmEntry(_ cpu: UInt32)
@_extern(c, "tarwin_watchdog_hard_interrupt")
func hardInterruptEntry(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer) -> UInt8

/// One interrupted frame, never dereferenced by the host composition.
func interruptContext() -> UnsafeRawPointer { UnsafeRawPointer(bitPattern: 0x5150)! }
@_extern(c, "tarwin_watchdog_pause") func pauseEntry()
@_extern(c, "tarwin_watchdog_resume_detection") func resumeDetectionEntry(_ now: UInt64)
@_extern(c, "tarwin_watchdog_arm") func armEntry(_ now: UInt64, _ dispatches: UInt64) -> Bool
@_extern(c, "tarwin_watchdog_service") func serviceEntry(_ now: UInt64, _ dispatches: UInt64) -> UInt8
@_extern(c, "tarwin_watchdog_next_service_time") func nextServiceTimeEntry() -> UInt64
@_extern(c, "tarwin_watchdog_suspend") func suspendEntry() -> Bool
@_extern(c, "tarwin_watchdog_resume") func resumeEntry(_ now: UInt64, _ dispatches: UInt64) -> Bool
@_extern(c, "tarwin_watchdog_extend") func extendEntry() -> Bool
@_extern(c, "tarwin_watchdog_hardware_present") func hardwarePresentEntry() -> Bool
@_extern(c, "tarwin_watchdog_take_reset_indication") func takeResetIndicationEntry() -> UInt8

/// The platform behind the watchdog symbols.
final class WatchdogWorld: @unchecked Sendable {
  private let lock = NSLock()
  var maximum: UInt64 = 1_000_000_000_000
  var startAnswer = true
  var serviceAnswer = true
  var stopAnswer = true
  var resetIndication: UInt8 = 2
  var hardArmAnswer = true
  var hardClaimAnswer: UInt8 = 1
  private(set) var starts: [UInt64] = []
  private(set) var services = 0
  private(set) var stops = 0
  private(set) var resetIndicationReads = 0
  private(set) var hardArms: [UInt32] = []
  private(set) var hardDisarms: [UInt32] = []
  private(set) var hardClaims: [UInt32] = []
  private(set) var reports: [(kind: UInt8, cpu: UInt32, observer: UInt32, stalled: UInt64)] = []

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }
  func maximumTimeout() -> UInt64 { locked { maximum } }
  func start(_ timeout: UInt64) -> Bool {
    locked {
      starts.append(timeout)
      return startAnswer
    }
  }
  func service() -> Bool {
    locked {
      services += 1
      return serviceAnswer
    }
  }
  func stop() -> Bool {
    locked {
      stops += 1
      return stopAnswer
    }
  }
  func takeResetIndication() -> UInt8 {
    locked {
      resetIndicationReads += 1
      return resetIndication
    }
  }
  func hardArm(_ cpu: UInt32) -> Bool {
    locked {
      hardArms.append(cpu)
      return hardArmAnswer
    }
  }
  func hardDisarm(_ cpu: UInt32) {
    locked { hardDisarms.append(cpu) }
  }
  func hardClaim(_ cpu: UInt32) -> UInt8 {
    locked {
      hardClaims.append(cpu)
      return hardClaimAnswer
    }
  }
  func report(_ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalled: UInt64) {
    locked { reports.append((kind, cpu, observer, stalled)) }
  }
  func reportCount() -> Int { locked { reports.count } }
}

nonisolated(unsafe) var watchdogWorld: WatchdogWorld!

@_cdecl("tarwin_watchdog_platform_maximum_timeout") func mockMaximumTimeout() -> UInt64 {
  watchdogWorld.maximumTimeout()
}
@_cdecl("tarwin_watchdog_platform_start") func mockWatchdogStart(_ timeout: UInt64) -> Bool {
  watchdogWorld.start(timeout)
}
@_cdecl("tarwin_watchdog_platform_service") func mockWatchdogService() -> Bool {
  watchdogWorld.service()
}
@_cdecl("tarwin_watchdog_platform_stop") func mockWatchdogStop() -> Bool {
  watchdogWorld.stop()
}
@_cdecl("tarwin_watchdog_platform_take_reset_indication")
func mockWatchdogTakeResetIndication() -> UInt8 { watchdogWorld.takeResetIndication() }
@_cdecl("tarwin_watchdog_platform_lockup_report")
func mockLockupReport(_ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalled: UInt64) {
  watchdogWorld.report(kind, cpu, observer, stalled)
}
@_cdecl("tarwin_watchdog_platform_hard_arm") func mockHardArm(_ cpu: UInt32) -> Bool {
  watchdogWorld.hardArm(cpu)
}
@_cdecl("tarwin_watchdog_platform_hard_disarm") func mockHardDisarm(_ cpu: UInt32) {
  watchdogWorld.hardDisarm(cpu)
}
@_cdecl("tarwin_watchdog_platform_hard_claim") func mockHardClaim(_ cpu: UInt32) -> UInt8 {
  watchdogWorld.hardClaim(cpu)
}


final class WatchdogEntryTests: XCTestCase {
  private var storage: UnsafeMutableRawBufferPointer?
  private var panicStorage: UnsafeMutableRawBufferPointer?
  private let thresholds = LockupThresholds(softNanoseconds: 100, hardNanoseconds: 200)!
  private let policy = WatchdogPolicy(
    timeoutNanoseconds: 1_000, serviceIntervalNanoseconds: 50,
    lockups: LockupThresholds(softNanoseconds: 100, hardNanoseconds: 200)!)!

  override func setUp() {
    super.setUp()
    watchdogWorld = WatchdogWorld()
    world = World(cpus: 1, installed: false)
    watchdogInstallation = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)
  }

  override func tearDown() {
    watchdogInstallation = nil
    panicInstallation = nil
    earlyPanic.storeRelease(0)
    storage?.deallocate()
    storage = nil
    panicStorage?.deallocate()
    panicStorage = nil
    watchdogWorld = nil
    world?.finish()
    world = nil
    super.tearDown()
  }

  private func install(cpus: UInt32 = 4, image: KernelImageKind = .debug) -> Bool {
    guard let bytes = watchdogEntryBytesRequired(cpuCount: cpus) else { return false }
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    storage = memory
    return installWatchdogEntry(
      storage: memory, cpuCount: cpus, image: image, thresholds: thresholds,
      watchdogPolicy: policy)
  }

  func testUninstalledEntriesAreInert() {
    XCTAssertFalse(armEntry(0, 0))
    XCTAssertEqual(serviceEntry(0, 0), 0)
    XCTAssertEqual(nextServiceTimeEntry(), .max)
    XCTAssertFalse(extendEntry())
    XCTAssertEqual(takeResetIndicationEntry(), 2)
    XCTAssertEqual(watchdogWorld.resetIndicationReads, 0)
    XCTAssertFalse(hardSourceArmEntry(0))
    hardSourceDisarmEntry(0)
    XCTAssertEqual(hardInterruptEntry(0, 1_000, interruptContext()), 0)
    timerInterruptEntry(0, 1_000, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
    XCTAssertTrue(watchdogWorld.hardArms.isEmpty)
    XCTAssertTrue(watchdogWorld.hardDisarms.isEmpty)
    XCTAssertTrue(watchdogWorld.hardClaims.isEmpty)
  }

  func testASoftLockupIsReportedOncePerStallOnADebugImage() {
    XCTAssertTrue(install())
    cpuOnlineEntry(0, 0)
    noteScheduledEntry(0, 0)

    timerInterruptEntry(0, 99, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
    timerInterruptEntry(0, 100, interruptContext())
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 1)
    XCTAssertEqual(watchdogWorld.reports.first?.cpu, 0)
    XCTAssertEqual(watchdogWorld.reports.first?.observer, 0)
    XCTAssertGreaterThanOrEqual(watchdogWorld.reports.first?.stalled ?? 0, 100)

    timerInterruptEntry(0, 150, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 1)
    noteScheduledEntry(0, 150)
    timerInterruptEntry(0, 250, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 2)
  }

  func testANeighbourFindsACpuWhoseInterruptsHaveStopped() {
    XCTAssertTrue(install())
    cpuOnlineEntry(0, 0)
    cpuOnlineEntry(1, 0)
    // Both CPUs still schedule; CPU 1's interrupt heartbeat stays at zero.
    noteScheduledEntry(0, 249)
    noteScheduledEntry(1, 249)
    timerInterruptEntry(0, 249, interruptContext())
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 2)
    XCTAssertEqual(watchdogWorld.reports.first?.cpu, 1)
    XCTAssertEqual(watchdogWorld.reports.first?.observer, 0)
  }

  func testTheNmiEntryChecksTheCpuItRanOn() {
    XCTAssertTrue(install())
    cpuOnlineEntry(1, 0)
    noteScheduledEntry(1, 249)
    XCTAssertEqual(hardInterruptEntry(1, 249, interruptContext()), 1)
    XCTAssertEqual(watchdogWorld.hardClaims, [1])
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 2)
    XCTAssertEqual(watchdogWorld.reports.first?.cpu, 1)
    XCTAssertEqual(watchdogWorld.reports.first?.observer, 1)
  }

  func testAnotherOwnersPerformanceInterruptRunsNoLockupCheck() {
    XCTAssertTrue(install())
    watchdogWorld.hardClaimAnswer = 0
    cpuOnlineEntry(1, 0)
    noteScheduledEntry(1, 249)
    XCTAssertEqual(hardInterruptEntry(1, 249, interruptContext()), 0)
    XCTAssertEqual(watchdogWorld.hardClaims, [1])
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
  }

  func testAFailedHardSourceRestartStillRunsTheLockupCheck() {
    XCTAssertTrue(install())
    watchdogWorld.hardClaimAnswer = 2
    cpuOnlineEntry(1, 0)
    noteScheduledEntry(1, 249)
    XCTAssertEqual(hardInterruptEntry(1, 249, interruptContext()), 2)
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 2)
    XCTAssertEqual(watchdogWorld.reports.first?.cpu, 1)
  }

  func testAnInvalidHardClaimIsConsumedAsAFailedRestart() {
    XCTAssertTrue(install())
    watchdogWorld.hardClaimAnswer = 255
    cpuOnlineEntry(1, 0)
    noteScheduledEntry(1, 20)
    XCTAssertEqual(hardInterruptEntry(1, 20, interruptContext()), 2)
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
  }

  func testHardSourceArmAndDisarmReachOnlyValidCpus() {
    XCTAssertTrue(install(cpus: 2))
    XCTAssertTrue(hardSourceArmEntry(1))
    hardSourceDisarmEntry(1)
    watchdogWorld.hardArmAnswer = false
    XCTAssertFalse(hardSourceArmEntry(0))
    XCTAssertFalse(hardSourceArmEntry(2))
    hardSourceDisarmEntry(2)
    XCTAssertEqual(watchdogWorld.hardArms, [1, 0])
    XCTAssertEqual(watchdogWorld.hardDisarms, [1])
  }

  func testIdleAndPausedTimeAreNotLockups() {
    XCTAssertTrue(install())
    cpuOnlineEntry(0, 0)
    noteScheduledEntry(0, 0)
    cpuEnterIdleEntry(0)
    timerInterruptEntry(1, 1_000, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
    cpuExitIdleEntry(0, 1_000)
    noteScheduledEntry(0, 1_000)

    pauseEntry()
    timerInterruptEntry(0, 2_000, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
    resumeDetectionEntry(2_000)
    timerInterruptEntry(0, 2_100, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 1)
  }

  func testHardwareWatchdogServiceFollowsSchedulingProgress() {
    XCTAssertTrue(install())
    XCTAssertFalse(extendEntry())
    XCTAssertTrue(armEntry(0, 1))
    XCTAssertEqual(watchdogWorld.starts, [1_000])
    XCTAssertEqual(nextServiceTimeEntry(), 50)

    XCTAssertEqual(serviceEntry(10, 1), 2)
    XCTAssertEqual(serviceEntry(50, 1), 3)
    XCTAssertEqual(serviceEntry(50, 2), 1)
    XCTAssertEqual(watchdogWorld.services, 1)
    XCTAssertEqual(nextServiceTimeEntry(), 100)

    // The panic path's last service touches the hardware without changing
    // the servicer's schedule or its evidence of scheduling progress.
    XCTAssertTrue(extendEntry())
    XCTAssertEqual(watchdogWorld.services, 2)
    XCTAssertEqual(nextServiceTimeEntry(), 100)
    XCTAssertEqual(serviceEntry(100, 2), 3)
    XCTAssertEqual(serviceEntry(100, 3), 1)
  }

  func testSuspendAndResumeMoveTheHardwareCountdown() {
    XCTAssertTrue(install())
    XCTAssertTrue(armEntry(0, 1))
    XCTAssertTrue(suspendEntry())
    XCTAssertEqual(watchdogWorld.stops, 1)
    XCTAssertEqual(serviceEntry(100, 2), 4)
    XCTAssertTrue(resumeEntry(200, 2))
    XCTAssertEqual(watchdogWorld.starts, [1_000, 1_000])
    XCTAssertEqual(nextServiceTimeEntry(), 250)
  }

  func testAPlatformTooSmallForThePolicyInstallsDetectionWithoutAServicer() {
    watchdogWorld.maximum = 999
    XCTAssertTrue(install())
    XCTAssertFalse(hardwarePresentEntry())
    // Lockup detection stands on its own (PN-065).
    cpuOnlineEntry(0, 0)
    noteScheduledEntry(0, 0)
    timerInterruptEntry(0, 100, interruptContext())
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 1)
    // Nothing is armed, nothing touches the hardware symbols, and the
    // suspend answer is vacuously true.
    XCTAssertTrue(watchdogWorld.starts.isEmpty)
    XCTAssertFalse(armEntry(0, 1))
    XCTAssertEqual(serviceEntry(1_000, 2), 4)
    XCTAssertEqual(nextServiceTimeEntry(), .max)
    XCTAssertFalse(extendEntry())
    XCTAssertTrue(suspendEntry())
    XCTAssertTrue(resumeEntry(1_000, 2))
    XCTAssertEqual(watchdogWorld.services, 0)
    XCTAssertEqual(watchdogWorld.stops, 0)
  }

  func testAPlatformWithNoWatchdogHardwareInstallsDetectionWithoutAServicer() {
    // A zero maximum timeout is the absence of the hardware itself (PN-065).
    watchdogWorld.maximum = 0
    XCTAssertTrue(install())
    XCTAssertFalse(hardwarePresentEntry())
    cpuOnlineEntry(0, 0)
    noteScheduledEntry(0, 0)
    timerInterruptEntry(0, 100, interruptContext())
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 1)
    XCTAssertFalse(armEntry(0, 1))
    XCTAssertEqual(serviceEntry(1_000, 2), 4)
    XCTAssertTrue(watchdogWorld.starts.isEmpty)
    XCTAssertEqual(watchdogWorld.services, 0)
  }

  func testCapableHardwareReportsPresent() {
    XCTAssertTrue(install())
    XCTAssertTrue(hardwarePresentEntry())
  }

  func testResetIndicationComesFromHardwareEvenWhenItCannotCountThePolicy() {
    watchdogWorld.maximum = 999
    watchdogWorld.resetIndication = 1
    XCTAssertTrue(install())
    XCTAssertFalse(hardwarePresentEntry())
    XCTAssertEqual(takeResetIndicationEntry(), 1)
    XCTAssertEqual(watchdogWorld.resetIndicationReads, 1)
  }

  func testResetIndicationIsUnknownWithoutHardwareAndInvalidAnswersAreNotTrusted() {
    watchdogWorld.resetIndication = 1
    watchdogWorld.maximum = 0
    XCTAssertTrue(install())
    XCTAssertEqual(takeResetIndicationEntry(), 2)
    XCTAssertEqual(watchdogWorld.resetIndicationReads, 0)

    watchdogInstallation = nil
    storage?.deallocate()
    storage = nil
    watchdogWorld = WatchdogWorld()
    watchdogWorld.resetIndication = 3
    XCTAssertTrue(install())
    XCTAssertEqual(takeResetIndicationEntry(), 2)
    XCTAssertEqual(watchdogWorld.resetIndicationReads, 1)
  }

  func testAReleaseLockupPanicsThroughThePanicEntry() {
    XCTAssertTrue(install(cpus: 1, image: .release))
    let bytes = panicEntryBytesRequired(cpuCount: 1, registerCapacity: 16, frameCapacity: 4)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    panicStorage = memory
    XCTAssertTrue(
      installPanicEntry(
        storage: memory, cpuCount: 1, registerCapacity: 16, frameCapacity: 4, image: .release))

    cpuOnlineEntry(0, 0)
    noteScheduledEntry(0, 0)
    Thread.detachNewThread {
      timerInterruptEntry(0, 100, interruptContext())
    }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, world.halted.isEmpty {
      Thread.sleep(forTimeInterval: 0.001)
    }
    XCTAssertFalse(world.halted.isEmpty)
    XCTAssertTrue(world.journal.contains("reset"))
    guard let published = world.published.first,
      let decoded = PanicCauseEncoding.decode(byteCount: published.count, { published[$0] })
    else {
      XCTFail("the panic did not publish a decodable cause")
      return
    }
    XCTAssertEqual(decoded.cause.code, .lockupDetected)
    XCTAssertEqual(decoded.cause.reason, .softLockup)
    XCTAssertEqual(decoded.cause.cpu, 0)
    XCTAssertEqual(world.captureContexts[0], UInt(bitPattern: interruptContext()))
  }

  /// The scheduler's call is a fixed-cost heartbeat, even when every CPU of
  /// the largest machine the kernel admits is monitored.
  func testScheduledHeartbeatBenchmark() {
    XCTAssertTrue(install(cpus: 4_096))
    cpuOnlineEntry(0, 0)
    measure {
      var now: UInt64 = 0
      for _ in 0..<20_000 {
        noteScheduledEntry(0, now)
        now += 1
      }
    }
  }
}
