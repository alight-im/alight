import Foundation
import Synchronization
import TarwinSched
@testable import TarwinSchedKernel
import TarwinTime
import XCTest

/// Positive owner evidence is part of every scheduler sleep-timer queue
/// mutation: arm, cancellation, expiration draining and CPU-offline ownership
/// transfer. These host tests exercise the exact interleavings in which that
/// evidence is absent before mutation or withdrawn after a successful arm.
final class SleepTimerOwnershipTests: XCTestCase {
  private let millisecond: UInt64 = 1_000_000

  /// A platform that cannot prove the live registration owns this exact
  /// sleep queue refuses before the arm. No timer enters the queue and no
  /// comparator publication can be made from unproved ownership evidence.
  func testSleepTimerOwnershipMismatchRefusesBeforeArmOrProgram() {
    let world = HostWorld(cpus: 1)
    world.sleepTimerQueueOwnershipValid = false
    let result = Mutex<(end: KernelSleepEnd?, programs: UInt64, timers: Int)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let before = world.timerDeadlinePrograms
      let end = scheduler.sleep(until: scheduler.monotonic() + 20 * millisecond, tolerance: .strict)
      let programs = world.timerDeadlinePrograms - before
      let timers = scheduler.timers(0).pointee.count
      result.withLock { $0 = (end, programs, timers) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish(seconds: 5))
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.end, .refused)
    XCTAssertEqual(seen?.programs, 0)
    XCTAssertEqual(seen?.timers, 0)
  }

  /// Direct waits share the sleep queue's owner boundary. A missing positive
  /// proof refuses before the direct operation is entered: its body never
  /// runs, no timer enters the queue and no comparator publication is made.
  func testDirectOwnershipMismatchRefusesBeforeArmOrProgram() {
    let world = HostWorld(cpus: 1)
    world.sleepTimerQueueOwnershipValid = false
    let result = Mutex<(entered: Bool, outcome: Bool, programs: UInt64, timers: Int)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let before = world.timerDeadlinePrograms
      var entered = false
      let outcome = scheduler.direct(
        deadline: scheduler.monotonic() + 20 * millisecond, tolerance: .strict
      ) { _ in
        entered = true
        return 0
      }
      result.withLock {
        $0 = (
          entered: entered, outcome: outcome != nil,
          programs: world.timerDeadlinePrograms - before,
          timers: scheduler.timers(0).pointee.count
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish(seconds: 5))
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.entered, false)
    XCTAssertEqual(seen?.outcome, false)
    XCTAssertEqual(seen?.programs, 0)
    XCTAssertEqual(seen?.timers, 0)
  }

  /// Direct waits use the same sleep-timer queue. If ownership evidence is
  /// withdrawn before a direct operation takes its timer back, the operation
  /// still ends but preserves the live key; the next direct operation retires
  /// that key once exact ownership evidence is valid again.
  func testRefusedDirectCancellationPreservesExactTimerEvidence() {
    let world = HostWorld(cpus: 2)
    struct Seen {
      var firstEnd: KernelDirectEnd?
      var keptTimer = false
      var queueCount = 0
      var secondEnd: KernelDirectEnd?
      var postTimer = true
      var postQueueCount = -1
    }
    let result = Mutex<Seen?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let firstEnd = scheduler.direct(
        deadline: scheduler.monotonic() + 60_000 * millisecond, tolerance: .strict
      ) { _ in
        world.sleepTimerQueueOwnershipValid = false
        return 0
      }?.1
      let record = world.records[1]
      let timerCPU = record.sleepCPU
      let queueCount = timerCPU >= 0 ? scheduler.timers(timerCPU).pointee.count : -1
      world.sleepTimerQueueOwnershipValid = true
      let secondEnd = scheduler.direct(
        deadline: scheduler.monotonic() + 5 * millisecond, tolerance: .strict
      ) { _ in 0 }?.1
      let post = world.records[1]
      let postQueueCount = (0..<world.cpus).reduce(0) { $0 + scheduler.timers($1).pointee.count }
      result.withLock {
        $0 = Seen(
          firstEnd: firstEnd, keptTimer: record.sleepTimer != nil, queueCount: queueCount,
          secondEnd: secondEnd, postTimer: post.sleepTimer != nil,
          postQueueCount: postQueueCount)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish(seconds: 5))
    guard let seen = result.withLock({ $0 }) else {
      XCTFail("the direct thread did not report")
      return
    }
    XCTAssertEqual(seen.firstEnd, .resumed)
    XCTAssertTrue(seen.keptTimer)
    XCTAssertEqual(seen.queueCount, 1)
    XCTAssertEqual(seen.secondEnd, .resumed)
    XCTAssertFalse(seen.postTimer)
    XCTAssertEqual(seen.postQueueCount, 0)
  }

  /// If owner evidence is withdrawn between an early wake and the timer
  /// cancellation it causes, fail-closed cancellation must not erase the
  /// record of the live queue entry. Keeping the key, deadline and owner CPU
  /// is what prevents a later expiration or migration audit from treating
  /// the still-armed timer as unattributed memory. When valid evidence
  /// returns, the next sleep retires that entry before arming its own.
  func testRefusedEarlyWakeCancellationPreservesExactTimerEvidence() {
    let world = HostWorld(cpus: 2)
    struct Seen {
      var end: KernelSleepEnd?
      var keptTimer = false
      var timerCPU = -1
      var queueCount = 0
      var recoveredEnd: KernelSleepEnd?
      var postTimer = false
      var postQueueCount = -2
    }
    let result = Mutex<Seen?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        let end = scheduler.sleep(
          until: scheduler.monotonic() + 60_000 * millisecond, tolerance: .strict)
        let record = world.records[2]
        let timerCPU = record.sleepCPU
        let queueCount = timerCPU >= 0 ? scheduler.timers(timerCPU).pointee.count : -1
        world.sleepTimerQueueOwnershipValid = true
        let recoveredEnd = scheduler.sleep(
          until: scheduler.monotonic() + 5 * millisecond, tolerance: .strict)
        let post = world.records[2]
        let postQueueCount = (0..<world.cpus).reduce(0) { $0 + scheduler.timers($1).pointee.count }
        result.withLock {
          $0 = Seen(
            end: end, keptTimer: record.sleepTimer != nil, timerCPU: timerCPU,
            queueCount: queueCount, recoveredEnd: recoveredEnd,
            postTimer: post.sleepTimer != nil, postQueueCount: postQueueCount)
        }
        world.done.signal()
      }
      XCTAssertTrue(world.spin { world.records[2].sleepTimer != nil })
      world.sleepTimerQueueOwnershipValid = false
      XCTAssertTrue(world.spin { scheduler.wake(2) })
      scheduler.park()
    }
    XCTAssertTrue(world.finish(seconds: 5))
    guard let seen = result.withLock({ $0 }) else {
      XCTFail("the woken thread did not report")
      return
    }
    XCTAssertEqual(seen.end, .woken)
    XCTAssertTrue(seen.keptTimer)
    XCTAssertGreaterThanOrEqual(seen.timerCPU, 0)
    XCTAssertEqual(seen.queueCount, 1)
    XCTAssertEqual(seen.recoveredEnd, .deadline)
    XCTAssertFalse(seen.postTimer)
    XCTAssertEqual(seen.postQueueCount, 0)
  }
}
