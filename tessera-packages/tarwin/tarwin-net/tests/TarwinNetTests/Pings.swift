import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class PingTrackerTests: XCTestCase {
  private func withTracker<R>(capacity: Int, _ body: (PingTracker) -> R) -> R {
    var words = [UInt64](repeating: 0, count: PingTracker.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer {
      body(PingTracker(formatting: $0, capacity: capacity)!)
    }
  }

  private func drain(_ tracker: PingTracker) -> [PingOutcome] {
    var out: [PingOutcome] = []
    while let outcome = tracker.firstOutcome {
      out.append(outcome)
      XCTAssertTrue(tracker.removeFirstOutcome())
    }
    XCTAssertFalse(tracker.removeFirstOutcome())
    return out
  }

  func testAgreesWithArrayOracleThroughChurn() {
    withTracker(capacity: 64) { tracker in
      var outstanding: [UInt16: (sentAt: UInt64, deadline: UInt64)] = [:]
      var order: [UInt16] = []
      var outcomes: [PingOutcome] = []
      var random: UInt64 = 29
      func next() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 33
      }
      var clock: UInt64 = 1_000
      var sequence: UInt16 = 0
      for _ in 0..<4_000 {
        clock &+= next() % 50
        switch next() % 4 {
        case 0, 1:
          sequence &+= 1
          let deadline = clock &+ 3_000
          let admitted = tracker.record(sequence: sequence, sentAt: clock, deadline: deadline)
          if outstanding[sequence] == nil && outstanding.count == 64 {
            XCTAssertFalse(admitted)
          } else {
            XCTAssertTrue(admitted)
            if outstanding[sequence] == nil { order.append(sequence) }
            outstanding[sequence] = (clock, deadline)
          }
        case 2:
          let victim = UInt16(truncatingIfNeeded: next())
          let replied = tracker.reply(sequence: victim, at: clock)
          if let held = outstanding.removeValue(forKey: victim) {
            XCTAssertTrue(replied)
            order.removeAll { $0 == victim }
            outcomes.append(.reply(sequence: victim, roundTrip: clock &- held.sentAt))
          } else {
            XCTAssertFalse(replied)
          }
        default:
          tracker.sweep(at: clock)
          for key in order where clock >= outstanding[key]!.deadline {
            outcomes.append(.timeout(sequence: key))
            outstanding.removeValue(forKey: key)
          }
          order.removeAll { outstanding[$0] == nil }
        }
        XCTAssertEqual(tracker.count, outstanding.count)
        // Drain in step with the oracle: the tracker's ring is bounded and
        // overwrites its oldest when the owner stops draining, so the
        // comparison only means anything drained pass by pass.
        let expected = outcomes
        outcomes.removeAll()
        XCTAssertEqual(drain(tracker), expected)
      }
      XCTAssertEqual(drain(tracker), [])
    }
  }

  func testReplyAndTimeoutOutcomesKeepEmissionOrder() {
    withTracker(capacity: 8) { tracker in
      let s1 = tracker.nextSequence()
      let s2 = tracker.nextSequence()
      let s3 = tracker.nextSequence()
      XCTAssertEqual([s1, s2, s3], [1, 2, 3])
      XCTAssertTrue(tracker.record(sequence: s1, sentAt: 100, deadline: 3_100))
      XCTAssertTrue(tracker.record(sequence: s2, sentAt: 200, deadline: 3_200))
      XCTAssertTrue(tracker.record(sequence: s3, sentAt: 300, deadline: 3_300))
      XCTAssertTrue(tracker.reply(sequence: s2, at: 500))
      tracker.sweep(at: 3_100)
      XCTAssertEqual(tracker.count, 1)
      XCTAssertEqual(
        drain(tracker),
        [.reply(sequence: s2, roundTrip: 300), .timeout(sequence: s1)])
      // The expired sweep is a prefix: s3's later deadline survives the
      // pass that expired s1 even though s1 was older.
      XCTAssertTrue(tracker.reply(sequence: s3, at: 3_400))
      XCTAssertEqual(drain(tracker), [.reply(sequence: s3, roundTrip: 3_100)])
    }
  }

  func testUndrainedOverflowOverwritesOldest() {
    withTracker(capacity: 4) { tracker in
      for i: UInt16 in 1...4 {
        XCTAssertTrue(tracker.record(sequence: i, sentAt: UInt64(i) * 10, deadline: 1_000))
      }
      XCTAssertFalse(tracker.record(sequence: 5, sentAt: 50, deadline: 1_000))
      for i: UInt16 in 1...4 { XCTAssertTrue(tracker.reply(sequence: i, at: 100)) }
      // Four outcomes fill the ring; two more completions overwrite the
      // oldest undrained ones.
      for i: UInt16 in 5...6 {
        XCTAssertTrue(tracker.record(sequence: i, sentAt: 200, deadline: 2_000))
        XCTAssertTrue(tracker.reply(sequence: i, at: 300))
      }
      XCTAssertEqual(tracker.outcomesHeld, 4)
      XCTAssertEqual(
        drain(tracker),
        [
          .reply(sequence: 3, roundTrip: 70), .reply(sequence: 4, roundTrip: 60),
          .reply(sequence: 5, roundTrip: 100), .reply(sequence: 6, roundTrip: 100),
        ])
    }
  }

  func testReemittedSequenceReplacesItsFirstTracking() {
    withTracker(capacity: 4) { tracker in
      XCTAssertTrue(tracker.record(sequence: 7, sentAt: 100, deadline: 3_100))
      XCTAssertTrue(tracker.record(sequence: 8, sentAt: 200, deadline: 3_200))
      XCTAssertTrue(tracker.record(sequence: 7, sentAt: 400, deadline: 3_400))
      XCTAssertEqual(tracker.count, 2)
      tracker.sweep(at: 3_200)
      // The first emission of 7 is gone, so only 8 expires at its deadline.
      XCTAssertEqual(drain(tracker), [.timeout(sequence: 8)])
      XCTAssertTrue(tracker.reply(sequence: 7, at: 3_500))
      XCTAssertEqual(drain(tracker), [.reply(sequence: 7, roundTrip: 3_100)])
    }
  }

  func testMovingKeepsRequestsOutcomesAndSequence() {
    withTracker(capacity: 2) { small in
      withTracker(capacity: 8) { large in
        XCTAssertEqual(small.nextSequence(), 1)
        XCTAssertTrue(small.record(sequence: 1, sentAt: 100, deadline: 3_100))
        XCTAssertTrue(small.record(sequence: 2, sentAt: 200, deadline: 3_200))
        XCTAssertTrue(small.reply(sequence: 1, at: 500))
        XCTAssertFalse(small.move(into: small))
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.count, 0)
        XCTAssertEqual(small.outcomesHeld, 0)
        XCTAssertEqual(large.count, 1)
        XCTAssertEqual(drain(large), [.reply(sequence: 1, roundTrip: 400)])
        XCTAssertEqual(large.nextSequence(), 2, "the counter moves so reuse is impossible")
        // The moved request still expires at its original deadline.
        large.sweep(at: 3_200)
        XCTAssertEqual(drain(large), [.timeout(sequence: 2)])
      }
    }
  }

  func testSequenceReemissionReplacesTrackingInPlace() {
    withTracker(capacity: 1) { tracker in
      XCTAssertTrue(tracker.record(sequence: 7, sentAt: 10, deadline: 100))
      XCTAssertTrue(tracker.tracks(7))
      XCTAssertTrue(tracker.record(sequence: 7, sentAt: 50, deadline: 150))
      XCTAssertEqual(tracker.count, 1)
      XCTAssertTrue(tracker.reply(sequence: 7, at: 110))
      XCTAssertEqual(drain(tracker), [.reply(sequence: 7, roundTrip: 60)])
      tracker.sweep(at: 151)
      XCTAssertEqual(drain(tracker), [])
    }
  }

  func testStorageIsValidated() {
    let needed = PingTracker.storageWords(capacity: 2)!
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      let short = UnsafeMutableBufferPointer(rebasing: storage[..<(needed - 1)])
      XCTAssertNil(PingTracker(formatting: short, capacity: 2))
      XCTAssertNil(PingTracker(attaching: storage), "never formatted")
      XCTAssertNotNil(PingTracker(formatting: storage, capacity: 2))
      XCTAssertNotNil(PingTracker(attaching: storage))
      XCTAssertNil(PingTracker(attaching: short))
    }
    XCTAssertNil(PingTracker.storageWords(capacity: 0))
    XCTAssertNil(PingTracker.storageWords(capacity: PingTracker.capacityLimit + 1))
  }

  func testHostedTrackerMapGrowsAndKeepsEverything() {
    var map = PingTrackerMap()
    for i in 0..<40 {
      _ = map.nextSequence()
      map.record(sequence: UInt16(i + 1), sentAt: UInt64(i), deadline: 10_000)
    }
    for i: UInt16 in 1...20 { XCTAssertTrue(map.reply(sequence: i, at: 500)) }
    XCTAssertFalse(map.reply(sequence: 99, at: 500))
    map.sweep(at: 10_000)
    var replies = 0, timeouts = 0
    while let outcome = map.firstOutcome() {
      switch outcome {
      case .reply: replies += 1
      case .timeout: timeouts += 1
      }
      map.removeFirstOutcome()
    }
    XCTAssertEqual([replies, timeouts], [20, 20])
  }
}

/// Matching one reply and sweeping expired requests cannot cost more
/// because unrelated requests are outstanding: the index is a keyed probe
/// and expiry walks only the expired prefix of the emission chain.
final class PingTrackerBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testChurnCostDoesNotGrowWithTheRequestsOutstanding() {
    func measure(outstanding: Int) -> UInt64 {
      var words = [UInt64](repeating: 0, count: PingTracker.storageWords(capacity: outstanding)!)
      return words.withUnsafeMutableBufferPointer { storage in
        let tracker = PingTracker(formatting: storage, capacity: outstanding)!
        // Half the capacity is pinned down by far-future requests that are
        // never swept; churn the other half through reply/record against
        // them, draining each outcome as it is produced.
        for n in 0..<UInt64(outstanding / 2) {
          XCTAssertTrue(
            tracker.record(sequence: UInt16(n + 1), sentAt: 100, deadline: 1_000_000_000))
        }
        var best = UInt64.max
        var matched: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<50_000 {
            let sequence = UInt16(outstanding / 2 + round % (outstanding / 2))
            if tracker.reply(sequence: sequence, at: 500) {
              matched &+= 1
              tracker.removeFirstOutcome()
            }
            XCTAssertTrue(tracker.record(sequence: sequence, sentAt: 500, deadline: 3_500))
            tracker.sweep(at: 600)
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertGreaterThan(matched, 0)
        while tracker.firstOutcome != nil { tracker.removeFirstOutcome() }
        return best
      }
    }
    let sparse = measure(outstanding: 64)
    let dense = measure(outstanding: 32_768)
    print("ping-tracker sparse=\(sparse)ns dense=\(dense)ns")
    XCTAssertLessThanOrEqual(
      dense, sparse * 12, "ping churn grew from \(sparse) to \(dense) ns with requests outstanding")
  }
}
