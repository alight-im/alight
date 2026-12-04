import Foundation
import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceRestart
import XCTest

final class TimerQueueTests: XCTestCase {
  func testDueTimersFireOnceInDeadlineOrder() {
    var queue = DriverRestartTimerQueue()
    let late = queue.schedule(node: 3, afterMilliseconds: 50, now: 100)!
    let early = queue.schedule(node: 1, afterMilliseconds: 10, now: 100)!
    let middle = queue.schedule(node: 2, afterMilliseconds: 20, now: 100)!

    XCTAssertEqual(queue.liveCount, 3)
    XCTAssertEqual(queue.nextDeadline(), early.deadline)
    XCTAssertTrue(queue.fireDue(at: early.deadline - 1).isEmpty)
    XCTAssertEqual(queue.fireDue(at: middle.deadline), [early, middle])
    XCTAssertEqual(queue.timer(for: 1), nil)
    XCTAssertEqual(queue.timer(for: 2), nil)
    XCTAssertEqual(queue.timer(for: 3), late)
    XCTAssertEqual(queue.fireDue(at: late.deadline), [late])
    XCTAssertTrue(queue.isEmpty)
    XCTAssertTrue(queue.fireDue(at: UInt64.max).isEmpty)
  }

  func testReschedulingRetiresTheOldTokenAndFiresOnlyTheReplacement() {
    var queue = DriverRestartTimerQueue()
    let old = queue.schedule(node: 10, afterMilliseconds: 1_000, now: 0)!
    let replacement = queue.schedule(node: 10, afterMilliseconds: 10, now: 0)!

    XCTAssertNotEqual(old.generation, replacement.generation)
    XCTAssertEqual(queue.liveCount, 1)
    XCTAssertFalse(queue.cancel(old))
    XCTAssertEqual(queue.timer(for: 10), replacement)
    XCTAssertEqual(queue.fireDue(at: old.deadline), [replacement])
    XCTAssertTrue(queue.isEmpty)
  }

  func testExactCancellationCannotBeReplayedByAStaleToken() {
    var queue = DriverRestartTimerQueue()
    let first = queue.schedule(node: 10, afterMilliseconds: 10, now: 0)!
    XCTAssertTrue(queue.cancel(first))
    XCTAssertFalse(queue.cancel(first))
    let second = queue.schedule(node: 10, afterMilliseconds: 20, now: 0)!
    XCTAssertFalse(queue.cancel(first))
    XCTAssertEqual(queue.timer(for: 10), second)
    XCTAssertEqual(queue.fireDue(at: second.deadline), [second])
  }

  func testEqualDeadlinesFireInInsertionOrder() {
    var queue = DriverRestartTimerQueue()
    let nodes: [UInt64] = [90, 4, 77, 12]
    var expected: [DriverRestartTimer] = []
    for node in nodes {
      expected.append(queue.schedule(node: node, afterMilliseconds: 25, now: 8)!)
    }
    XCTAssertEqual(queue.fireDue(at: 33), expected)
  }

  func testRestartEffectsArmAndDisarmTheExactNodeTimer() {
    var queue = DriverRestartTimerQueue()
    let schedule: [DriverRestartEffect] = [
      .scheduleReplacement(node: 10, afterMilliseconds: 100)
    ]
    let armed = queue.applyRestartEffects(schedule, at: 40)
    XCTAssertEqual(armed.scheduled.count, 1)
    XCTAssertEqual(armed.cancelledNodes, [])
    let token = try! XCTUnwrap(armed.scheduled.first)
    XCTAssertEqual(queue.timer(for: 10), token)

    let request = RestartReplacementRequest(
      node: 10, group: 70, epochFloor: 1,
      restart: RestartInfo(count: 1, lastFailure: "test", state: nil))
    let disarmed = queue.applyRestartEffects([.startReplacement(request)], at: 140)
    XCTAssertEqual(disarmed.cancelledNodes, [10])
    XCTAssertTrue(queue.isEmpty)
    XCTAssertTrue(queue.fireDue(at: token.deadline).isEmpty)
  }

  func testMarkingFailedCancelsAPendingReplacementTimer() {
    var queue = DriverRestartTimerQueue()
    _ = queue.schedule(node: 10, afterMilliseconds: 100, now: 0)
    let update = queue.applyRestartEffects([.markFailed(node: 10, group: 70)], at: 10)
    XCTAssertEqual(update.cancelledNodes, [10])
    XCTAssertTrue(queue.isEmpty)
  }

  func testDeadlineAdditionSaturatesRatherThanWrappingIntoThePast() {
    var queue = DriverRestartTimerQueue()
    let token = queue.schedule(node: 10, afterMilliseconds: 2, now: UInt64.max - 1)!
    XCTAssertEqual(token.deadline, UInt64.max)
    XCTAssertTrue(queue.fireDue(at: UInt64.max - 1).isEmpty)
    XCTAssertEqual(queue.fireDue(at: UInt64.max), [token])
  }

  func testBoundedDrainLeavesLaterDueTimersLive() {
    var queue = DriverRestartTimerQueue()
    let first = queue.schedule(node: 1, afterMilliseconds: 1, now: 0)!
    let second = queue.schedule(node: 2, afterMilliseconds: 1, now: 0)!
    XCTAssertEqual(queue.fireDue(at: 1, limit: 1), [first])
    XCTAssertEqual(queue.timer(for: 2), second)
    XCTAssertEqual(queue.fireDue(at: 1), [second])
  }

  func testManySupersededTimersDoNotChangeLiveBehaviorOrLoseTheNewest() {
    var queue = DriverRestartTimerQueue()
    var newest: DriverRestartTimer?
    for round in 0..<10_000 {
      newest = queue.schedule(node: 10, afterMilliseconds: UInt64(10_000 + round), now: 0)
    }
    XCTAssertEqual(queue.liveCount, 1)
    XCTAssertEqual(queue.timer(for: 10), newest)
    XCTAssertEqual(queue.fireDue(at: UInt64.max), [newest].compactMap { $0 })
  }
}

final class TimerQueueBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measureReschedule(population: Int) -> Double {
    var queue = DriverRestartTimerQueue()
    for node in 1...population where node != 7 {
      XCTAssertNotNil(queue.schedule(node: UInt64(node), afterMilliseconds: 10_000, now: 0))
    }
    XCTAssertNotNil(queue.schedule(node: 7, afterMilliseconds: 10_000, now: 0))
    let rounds = 1_000
    let batches = 12
    var best = UInt64.max
    for batch in 0..<batches {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        XCTAssertNotNil(
          queue.schedule(
            node: 7, afterMilliseconds: UInt64(10_000 + round + batch), now: UInt64(round)))
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds)
  }

  func testReplacementRescheduleCostDoesNotGrowMateriallyWithUnrelatedTimers() {
    _ = measureReschedule(population: 16)
    let small = measureReschedule(population: 16)
    let large = measureReschedule(population: 8_192)
    print("DriverRestartTimerQueue reschedule: \(small) ns beside 16, \(large) ns beside 8192")
    XCTAssertLessThan(large, small * 4)
  }
}
