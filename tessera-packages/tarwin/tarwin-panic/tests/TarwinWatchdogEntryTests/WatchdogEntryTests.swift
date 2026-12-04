import Foundation
import XCTest

@testable import TarwinPanic
@testable import TarwinPanicEntry
@testable import TarwinWatchdogEntry

// The entries, called through their linked symbols as the kernel's scheduler
// and interrupt paths call them.
@_extern(c, "tarwin_watchdog_cpu_online") func cpuOnlineEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_cpu_offline") func cpuOfflineEntry(_ cpu: UInt32)
@_extern(c, "tarwin_watchdog_cpu_enter_idle") func cpuEnterIdleEntry(_ cpu: UInt32)
@_extern(c, "tarwin_watchdog_cpu_exit_idle") func cpuExitIdleEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_note_scheduled") func noteScheduledEntry(_ cpu: UInt32, _ now: UInt64)
@_extern(c, "tarwin_watchdog_timer_interrupt")
func timerInterruptEntry(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer)
@_extern(c, "tarwin_watchdog_hard_interrupt")
func hardInterruptEntry(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer)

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

/// The platform behind the watchdog symbols.
final class WatchdogWorld: @unchecked Sendable {
  private let lock = NSLock()
  var maximum: UInt64 = 1_000_000_000_000
  var startAnswer = true
  var serviceAnswer = true
  var stopAnswer = true
  private(set) var starts: [UInt64] = []
  private(set) var services = 0
  private(set) var stops = 0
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
@_cdecl("tarwin_watchdog_platform_lockup_report")
func mockLockupReport(_ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalled: UInt64) {
  watchdogWorld.report(kind, cpu, observer, stalled)
}


/// What a release-image lockup reaches through the panic entries.
final class PanicProbe: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var published: [[UInt8]] = []
  private(set) var reset = false
  private(set) var halted = false
  private(set) var capturedContextBits: UInt?

  func publish(_ bytes: [UInt8]) {
    lock.lock()
    published.append(bytes)
    lock.unlock()
  }
  func noteReset() {
    lock.lock()
    reset = true
    lock.unlock()
  }
  func noteHalted() {
    lock.lock()
    halted = true
    lock.unlock()
  }
  func noteCapture(context: UnsafeRawPointer?) {
    lock.lock()
    capturedContextBits = context.map { UInt(bitPattern: $0) } ?? 0
    lock.unlock()
  }
  func snapshot() -> (published: [[UInt8]], reset: Bool, halted: Bool, contextBits: UInt?) {
    lock.lock()
    defer { lock.unlock() }
    return (published, reset, halted, capturedContextBits)
  }
}

nonisolated(unsafe) var panicProbe: PanicProbe!

// The composition-side panic symbols the panic entries reach.
@_cdecl("tarwin_panic_platform_cpu") func panicMockCPU() -> UInt32 { 0 }
@_cdecl("tarwin_panic_platform_mask_interrupts") func panicMockMask() {}
@_cdecl("tarwin_panic_platform_monotonic_now") func panicMockNow() -> UInt64 { 0 }
@_cdecl("tarwin_panic_platform_relax") func panicMockRelax() {}
@_cdecl("tarwin_panic_platform_is_online") func panicMockOnline(_ cpu: UInt32) -> Bool { false }
@_cdecl("tarwin_panic_platform_capture")
func panicMockCapture(_ cpu: UInt32, _ context: UnsafeRawPointer?) {
  panicProbe.noteCapture(context: context)
}
@_cdecl("tarwin_panic_platform_extend_watchdog") func panicMockExtend() {}
@_cdecl("tarwin_panic_platform_publish")
func panicMockPublish(_ bytes: UnsafePointer<UInt8>, _ count: Int) {
  panicProbe.publish(Array(UnsafeBufferPointer(start: bytes, count: count)))
}
@_cdecl("tarwin_panic_platform_request_stop") func panicMockRequestStop(_ cpu: UInt32) {}
@_cdecl("tarwin_panic_platform_force_stop") func panicMockForceStop(_ cpu: UInt32) {}
@_cdecl("tarwin_panic_platform_write_record")
func panicMockWriteRecord(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt8 { 1 }
@_cdecl("tarwin_panic_platform_write_kernel_dump") func panicMockDump() -> Bool { false }
@_cdecl("tarwin_panic_platform_reset") func panicMockReset() { panicProbe.noteReset() }
@_cdecl("tarwin_panic_platform_halt") func panicMockHalt() {
  panicProbe.noteHalted()
  while true { Thread.sleep(forTimeInterval: 3600) }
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
    panicProbe = PanicProbe()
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
    timerInterruptEntry(0, 1_000, interruptContext())
    XCTAssertEqual(watchdogWorld.reportCount(), 0)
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
    hardInterruptEntry(1, 249, interruptContext())
    XCTAssertEqual(watchdogWorld.reports.first?.kind, 2)
    XCTAssertEqual(watchdogWorld.reports.first?.cpu, 1)
    XCTAssertEqual(watchdogWorld.reports.first?.observer, 1)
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
    while Date() < deadline, !panicProbe.snapshot().halted {
      Thread.sleep(forTimeInterval: 0.001)
    }
    let outcome = panicProbe.snapshot()
    XCTAssertTrue(outcome.halted)
    XCTAssertTrue(outcome.reset)
    guard let published = outcome.published.first,
      let decoded = PanicCauseEncoding.decode(byteCount: published.count, { published[$0] })
    else {
      XCTFail("the panic did not publish a decodable cause")
      return
    }
    XCTAssertEqual(decoded.cause.code, .lockupDetected)
    XCTAssertEqual(decoded.cause.reason, .softLockup)
    XCTAssertEqual(decoded.cause.cpu, 0)
    XCTAssertEqual(outcome.contextBits, UInt(bitPattern: interruptContext()))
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
