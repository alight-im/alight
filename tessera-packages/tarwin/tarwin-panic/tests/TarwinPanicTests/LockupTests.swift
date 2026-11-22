import Foundation
import KCore
import XCTest

@testable import TarwinPanic

final class LockupTests: XCTestCase {
  final class Rig {
    let slots: UnsafeMutableBufferPointer<LockupSlot>
    let bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>
    let detector: UnsafeMutablePointer<LockupDetector>

    init(cpus: UInt32, image: KernelImageKind = .release, thresholds: LockupThresholds = .specified)
    {
      slots = .allocate(capacity: Int(cpus))
      bitmap = .allocate(capacity: LockupDetector.bitmapWords(cpuCount: cpus))
      detector = .allocate(capacity: 1)
      detector.initialize(
        to: LockupDetector(
          slots: slots, bitmap: bitmap, cpuCount: cpus, thresholds: thresholds, image: image)!)
    }
    deinit {
      detector.deinitialize(count: 1)
      detector.deallocate()
      bitmap.deallocate()
      slots.deallocate()
    }
    var d: LockupDetector { _read { yield detector.pointee } }
    var soft: UInt64 { detector.pointee.thresholds.softNanoseconds }
    var hard: UInt64 { detector.pointee.thresholds.hardNanoseconds }
  }

  private let t0: UInt64 = 5_000_000_000

  func testSpecifiedIntervalsAreTenAndTwentySeconds() {
    // Section 30.2 item 2 is normative: a CPU that scheduled 10 s ago is
    // flagged, one that scheduled a nanosecond more recently is not.
    let rig = Rig(cpus: 1)
    rig.d.cpuOnline(0, now: 0)
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: 9_999_999_999), .healthy)
    XCTAssertNotEqual(rig.d.checkSoft(cpu: 0, now: 10_000_000_000), .healthy)
    XCTAssertEqual(rig.d.checkHard(cpu: 0, now: 19_999_999_999), .healthy)
    XCTAssertNotEqual(rig.d.checkHard(cpu: 0, now: 20_000_000_000), .healthy)
  }

  func testACPUThatKeepsSchedulingIsNeverFlagged() {
    let rig = Rig(cpus: 2)
    rig.d.cpuOnline(0, now: t0)
    var now = t0
    for _ in 0..<100 {
      now += rig.soft - 1
      XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: now), .healthy)
      rig.d.noteScheduled(cpu: 0, now: now)
      rig.d.noteInterrupt(cpu: 0, now: now)
    }
    XCTAssertEqual(rig.d.checkHard(cpu: 0, now: now + rig.hard - 1), .healthy)
  }

  func testSoftLockupPanicsAReleaseImageWithTheStallItMeasured() {
    let rig = Rig(cpus: 4)
    rig.d.cpuOnline(2, now: t0)
    // Interrupts keep arriving; the scheduler does not run.
    rig.d.noteInterrupt(cpu: 2, now: t0 + rig.soft + 5)
    guard case .panic(let report) = rig.d.checkSoft(cpu: 2, now: t0 + rig.soft + 5) else {
      return XCTFail("not flagged")
    }
    XCTAssertEqual(report.kind, .soft)
    XCTAssertEqual(report.cpu, 2)
    XCTAssertEqual(report.stalledNanoseconds, rig.soft + 5)
    XCTAssertEqual(report.cause.code, .lockupDetected)
    XCTAssertEqual(report.cause.reason, .softLockup)
    XCTAssertEqual(report.cause.cpu, 2)
    // It is not a hard lockup.
    XCTAssertEqual(rig.d.checkHard(cpu: 2, now: t0 + rig.soft + 5), .healthy)
  }

  func testHardLockupIsFoundFromNMIContextOnTheStalledCPU() {
    let rig = Rig(cpus: 2)
    rig.d.cpuOnline(1, now: t0)
    guard case .panic(let report) = rig.d.checkHard(cpu: 1, now: t0 + rig.hard) else {
      return XCTFail("not flagged")
    }
    XCTAssertEqual(report.kind, .hard)
    XCTAssertEqual(report.cause.reason, .hardLockup)
    XCTAssertEqual(report.observer, 1)
  }

  func testHardLockupIsFoundByTheNeighbourWhoseTimerStillRuns() {
    let rig = Rig(cpus: 4)
    for cpu in 0..<4 as Range<UInt32> { rig.d.cpuOnline(cpu, now: t0) }
    let now = t0 + rig.hard
    for cpu in [0, 1, 3] as [UInt32] {
      rig.d.noteInterrupt(cpu: cpu, now: now)
      rig.d.noteScheduled(cpu: cpu, now: now)
    }
    XCTAssertEqual(rig.d.checkNeighbour(observer: 0, now: now), .healthy)
    XCTAssertEqual(rig.d.checkNeighbour(observer: 2, now: now), .healthy)
    XCTAssertEqual(rig.d.checkNeighbour(observer: 3, now: now), .healthy)
    guard case .panic(let report) = rig.d.checkNeighbour(observer: 1, now: now) else {
      return XCTFail("stalled CPU 2 not found by CPU 1")
    }
    XCTAssertEqual(report.cpu, 2)
    XCTAssertEqual(report.observer, 1)
    XCTAssertEqual(report.cause.subject, 1)
  }

  func testEveryMonitoredCPUHasExactlyOneObserver() {
    let cpus: UInt32 = 200
    let rig = Rig(cpus: cpus)
    var monitored = Set<UInt32>()
    for cpu in 0..<cpus where cpu % 3 != 1 && cpu != 64 && cpu != 199 {
      rig.d.cpuOnline(cpu, now: t0)
      monitored.insert(cpu)
    }
    rig.d.enterIdle(cpu: 0)
    monitored.remove(0)
    var observed: [UInt32: Int] = [:]
    for observer in monitored {
      guard let target = rig.d.neighbour(of: observer) else { return XCTFail("no neighbour") }
      XCTAssertTrue(monitored.contains(target))
      XCTAssertNotEqual(target, observer)
      observed[target, default: 0] += 1
    }
    XCTAssertEqual(Set(observed.keys), monitored)
    XCTAssertTrue(observed.values.allSatisfy { $0 == 1 })
  }

  func testALoneCPUHasNoNeighbour() {
    let rig = Rig(cpus: 130)
    rig.d.cpuOnline(77, now: t0)
    XCTAssertNil(rig.d.neighbour(of: 77))
    XCTAssertEqual(rig.d.checkNeighbour(observer: 77, now: t0 + rig.hard * 2), .healthy)
    XCTAssertNil(rig.d.neighbour(of: 130))
    // An unmonitored observer still finds the next monitored CPU.
    XCTAssertEqual(rig.d.neighbour(of: 100), 77)
    XCTAssertEqual(rig.d.neighbour(of: 3), 77)
  }

  func testIdleAndOfflineCPUsAreNotLockedUp() {
    let rig = Rig(cpus: 3)
    let late = t0 + rig.hard * 3
    // Never brought online.
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: late), .healthy)
    XCTAssertEqual(rig.d.checkHard(cpu: 0, now: late), .healthy)
    // Idle with its tick stopped.
    rig.d.cpuOnline(1, now: t0)
    rig.d.enterIdle(cpu: 1)
    XCTAssertEqual(rig.d.checkSoft(cpu: 1, now: late), .healthy)
    XCTAssertEqual(rig.d.checkHard(cpu: 1, now: late), .healthy)
    // Leaving idle starts the intervals afresh.
    rig.d.exitIdle(cpu: 1, now: late)
    XCTAssertEqual(rig.d.checkSoft(cpu: 1, now: late + rig.soft - 1), .healthy)
    XCTAssertNotEqual(rig.d.checkSoft(cpu: 1, now: late + rig.soft), .healthy)
    // Taken offline.
    rig.d.cpuOnline(2, now: t0)
    rig.d.cpuOffline(2)
    XCTAssertEqual(rig.d.checkHard(cpu: 2, now: late), .healthy)
    // Idle transitions do not resurrect an offline CPU.
    rig.d.exitIdle(cpu: 2, now: late)
    rig.d.enterIdle(cpu: 2)
    XCTAssertEqual(rig.d.checkHard(cpu: 2, now: late * 2), .healthy)
  }

  func testTimeSpentSuspendedOrInTheDebuggerCountsAgainstNoCPU() {
    let rig = Rig(cpus: 2)
    rig.d.cpuOnline(0, now: t0)
    rig.d.cpuOnline(1, now: t0)
    rig.d.pause()
    let wake = t0 + rig.hard * 10
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: wake), .healthy)
    XCTAssertEqual(rig.d.checkNeighbour(observer: 0, now: wake), .healthy)
    rig.d.resume(now: wake)
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: wake + rig.soft - 1), .healthy)
    XCTAssertEqual(rig.d.checkHard(cpu: 1, now: wake + rig.hard - 1), .healthy)
    // A CPU that stays stuck after the resume is still caught.
    XCTAssertNotEqual(rig.d.checkSoft(cpu: 0, now: wake + rig.soft), .healthy)
  }

  func testDebugImagesReportEachStallOnceAndKeepRunning() {
    let rig = Rig(cpus: 1, image: .debug)
    rig.d.cpuOnline(0, now: t0)
    let stalled = t0 + rig.soft
    guard case .report(let first) = rig.d.checkSoft(cpu: 0, now: stalled) else {
      return XCTFail("not reported")
    }
    XCTAssertEqual(first.kind, .soft)
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: stalled + 1_000), .healthy, "same stall")
    // Progress, then a new stall, is a new report.
    rig.d.noteScheduled(cpu: 0, now: stalled + 2_000)
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: stalled + 3_000), .healthy)
    guard case .report = rig.d.checkSoft(cpu: 0, now: stalled + 2_000 + rig.soft) else {
      return XCTFail("second stall not reported")
    }
  }

  func testAClockReadBeforeTheHeartbeatIsNotAStall() {
    let rig = Rig(cpus: 1)
    rig.d.cpuOnline(0, now: t0)
    XCTAssertEqual(rig.d.checkSoft(cpu: 0, now: t0 - 1), .healthy)
  }

  func testSetupIsValidated() {
    let slots = UnsafeMutableBufferPointer<LockupSlot>.allocate(capacity: 4)
    let bitmap = UnsafeMutableBufferPointer<KernelAtomicUInt64>.allocate(capacity: 1)
    defer {
      slots.deallocate()
      bitmap.deallocate()
    }
    XCTAssertTrue(
      LockupDetector(slots: slots, bitmap: bitmap, cpuCount: 0, image: .release) == nil)
    XCTAssertTrue(
      LockupDetector(slots: slots, bitmap: bitmap, cpuCount: 5, image: .release) == nil)
    XCTAssertTrue(
      LockupDetector(slots: slots, bitmap: bitmap, cpuCount: 4, image: .release) != nil)
    XCTAssertNil(LockupThresholds(softNanoseconds: 0, hardNanoseconds: 1))
    XCTAssertNil(LockupThresholds(softNanoseconds: 1, hardNanoseconds: 0))
    // Heartbeats never share a cache line.
    XCTAssertEqual(MemoryLayout<LockupSlot>.stride % 64, 0)
  }

  /// Heartbeats from every CPU at once while checks run: no false lockup.
  func testConcurrentHeartbeatsAndChecksRaiseNoFalseLockup() {
    let cpus: UInt32 = 8
    let rig = Rig(cpus: cpus)
    for cpu in 0..<cpus { rig.d.cpuOnline(cpu, now: 1) }
    struct Shared: @unchecked Sendable { let detector: UnsafeMutablePointer<LockupDetector> }
    let shared = Shared(detector: rig.detector)
    let clock = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: 1)
    clock.initialize(to: KernelAtomicUInt64(1))
    defer { clock.deallocate() }
    struct Clock: @unchecked Sendable { let value: UnsafeMutablePointer<KernelAtomicUInt64> }
    let time = Clock(value: clock)
    let failures = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: 1)
    failures.initialize(to: KernelAtomicUInt64(0))
    defer { failures.deallocate() }
    let failed = Clock(value: failures)
    DispatchQueue.concurrentPerform(iterations: Int(cpus)) { index in
      let cpu = UInt32(index)
      for _ in 0..<20_000 {
        // Each CPU advances the clock by far less than the soft interval.
        let now = time.value.pointee.wrappingAddAcquire(1_000).newValue
        shared.detector.pointee.noteInterrupt(cpu: cpu, now: now)
        shared.detector.pointee.noteScheduled(cpu: cpu, now: now)
        let read = time.value.pointee.loadAcquire()
        if shared.detector.pointee.checkSoft(cpu: cpu, now: read) != .healthy
          || shared.detector.pointee.checkHard(cpu: cpu, now: read) != .healthy
        {
          _ = failed.value.pointee.wrappingAddAcquire(1)
        }
      }
    }
    XCTAssertEqual(failures.pointee.loadAcquire(), 0)
  }

  /// The one call a timer interrupt makes covers both duties: the CPU's own
  /// scheduling stall, and its neighbour's missing interrupts.
  func testTheTimerInterruptEntryFindsBothKindsOfLockup() {
    let rig = Rig(cpus: 2)
    rig.d.cpuOnline(0, now: 0)
    rig.d.cpuOnline(1, now: 0)
    let soft = LockupThresholds.specified.softNanoseconds
    let hard = LockupThresholds.specified.hardNanoseconds
    // Both CPUs tick and schedule: healthy.
    var now: UInt64 = 0
    while now < 3 * hard {
      now += 1_000_000_000
      for cpu in [0, 1] as [UInt32] {
        rig.d.noteScheduled(cpu: cpu, now: now)
        XCTAssertEqual(rig.d.timerInterrupt(cpu: cpu, now: now), .healthy)
      }
    }
    // CPU 1 stops taking interrupts altogether; CPU 0 keeps scheduling.
    let stalled = now
    var found: LockupReport?
    while found == nil, now < stalled + 2 * hard {
      now += 1_000_000_000
      rig.d.noteScheduled(cpu: 0, now: now)
      if case .panic(let report) = rig.d.timerInterrupt(cpu: 0, now: now) { found = report }
    }
    XCTAssertEqual(found?.kind, .hard)
    XCTAssertEqual(found?.cpu, 1)
    XCTAssertEqual(found?.observer, 0)
    XCTAssertEqual(now - stalled, hard)

    // A CPU that takes its ticks but never schedules finds itself.
    let other = Rig(cpus: 2)
    other.d.cpuOnline(0, now: 0)
    other.d.cpuOnline(1, now: 0)
    now = 0
    var own: LockupReport?
    while own == nil, now < 2 * soft {
      now += 1_000_000_000
      other.d.noteScheduled(cpu: 1, now: now)
      XCTAssertEqual(other.d.timerInterrupt(cpu: 1, now: now), .healthy)
      if case .panic(let report) = other.d.timerInterrupt(cpu: 0, now: now) { own = report }
    }
    XCTAssertEqual(own?.kind, .soft)
    XCTAssertEqual(own?.cpu, 0)
    XCTAssertEqual(now, soft)
  }

  // MARK: Scale

  /// The tick path at the CPU limit: stamp, self-check and neighbour check
  /// cost the same whatever the CPU count, including with almost every CPU
  /// idle (the neighbour lookup is a bitmap search, not a walk over slots).
  func testTickPathBenchmarkAt4096CPUs() {
    let cpus: UInt32 = 4096
    let rig = Rig(cpus: cpus)
    for cpu in stride(from: UInt32(0), to: cpus, by: 1024) { rig.d.cpuOnline(cpu, now: 1) }
    var now: UInt64 = 1
    var unhealthy = 0
    measure {
      for _ in 0..<10 {
        now += 1_000_000
        for cpu in stride(from: UInt32(0), to: cpus, by: 1024) {
          rig.d.noteInterrupt(cpu: cpu, now: now)
          rig.d.noteScheduled(cpu: cpu, now: now)
        }
        for _ in 0..<1_000 {
          for cpu in stride(from: UInt32(0), to: cpus, by: 1024) {
            if rig.d.checkSoft(cpu: cpu, now: now) != .healthy { unhealthy += 1 }
            if rig.d.checkNeighbour(observer: cpu, now: now) != .healthy { unhealthy += 1 }
          }
        }
      }
    }
    // Checked once, outside the measured loop, so the assertion machinery
    // does not dominate what is measured.
    XCTAssertEqual(unhealthy, 0)
  }
}
