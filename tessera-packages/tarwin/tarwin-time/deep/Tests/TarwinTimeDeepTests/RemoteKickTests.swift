import TarwinTime
import TarwinTimeDeep
import XCTest

private struct RemoteFakeHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
  }
}

final class DeepRemoteKickTests: XCTestCase {
  private func withLane<Result>(
    centerCapacity: Int = 8, wakesSystem: Bool = false,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 16)
    var bootSlots = Array(repeating: TimerSlot(), count: 16)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: centerCapacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage,
            identities: DeepTimerLaneIdentities(monotonicQueue: 1, bootQueue: 2, center: 3)!,
            wakesSystem: wakesSystem)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  func testConcreteDeadlineWithoutAProgramRequiresAKick() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertEqual(
        deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 0),
        DeepRemoteComparatorNeed(action: .program(counter: 100), uncertain: false))
    }
  }

  func testLaterDeadlineDoesNotKickButEarlierDeadlineDoes() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 80, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      var hardware = RemoteFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 80, changed: true, uncertain: false))

      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 120, clock: clock, counter: 0, tolerance: .strict, cookie: 2))
      let later = deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 0)
      XCTAssertEqual(later.action, .none)
      XCTAssertFalse(later.requiresKick)

      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 60, clock: clock, counter: 0, tolerance: .strict, cookie: 3))
      XCTAssertEqual(
        deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 0),
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 60, programmed: 80), uncertain: false))
    }
  }

  func testAClosedWindowRequiresDrainingRatherThanACompareInThePast() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertEqual(
        deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 100),
        DeepRemoteComparatorNeed(action: .drainNow, uncertain: false))
    }
  }

  func testUnavailableDeadlineEvidenceDominatesIdleWakeEvidence() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      let source = try XCTUnwrap(lane.registerDeadlineSource(token: 20, domain: .monotonic))
      XCTAssertTrue(lane.publishDeadlineSource(source, publication: .unavailable))
      let now = try XCTUnwrap(clock.read(counter: 0))

      XCTAssertEqual(deepTimerLaneIdleWakePlan(lane: lane, at: now), .unavailable)
      let need = deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 0)
      XCTAssertTrue(need.uncertain)
      XCTAssertTrue(need.requiresKick)
    }
  }

  func testIdleWakePlanIsTheEarliestConcreteBootWindowWhenEvidenceIsComplete() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      _ = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 80, clock: clock, counter: 0, tolerance: .strict, cookie: 2))
      let now = try XCTUnwrap(clock.read(counter: 0))
      XCTAssertEqual(deepTimerLaneIdleWakePlan(lane: lane, at: now), .atBoot(80))
    }
  }

  func testAnUnreadableClockIsFailClosedKickEvidence() throws {
    try withLane { lane in
      var clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertTrue(clock.suspend(counter: 0))
      let need = deepRemoteComparatorNeed(clock: clock, lane: lane, counter: 0)
      XCTAssertEqual(need.action, .clockUnreadable)
      XCTAssertTrue(need.requiresKick)
    }
  }

  /// Remote kick evidence is a center-root and compare-word check. At a full
  /// source center it must not scan either the sources or the timer storage
  /// behind them.
  func testRemoteKickEvidenceBenchmark() throws {
    try withLane(centerCapacity: 130) { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      for token in 10..<130 {
        let source = try XCTUnwrap(
          lane.registerDeadlineSource(token: UInt64(token), domain: token % 2 == 0 ? .boot : .monotonic))
        XCTAssertTrue(
          lane.publishDeadlineSource(
            source, publication: .windowEnd(10_000 + UInt64(token) * 19)))
      }
      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for _ in 0..<1_024 {
            XCTAssertEqual(
              deepRemoteComparatorNeed(clock: clock, lane: lanePointer.pointee, counter: 0).action,
              .program(counter: 10_190))
          }
        }
      }
    }
  }

  func testRemoteArmSerializesEarlierKickEvidenceWithTheMutation() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      var hardware = RemoteFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 1_000, changed: true, uncertain: false))

      let result = lane.armAndRemoteNeed(
        on: .boot, deadline: 500, clock: clock, counter: 0, tolerance: .strict, cookie: 2)

      XCTAssertNotNil(result.mutation)
      XCTAssertEqual(
        result.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 500, programmed: 1_000), uncertain: false))
    }
  }

  func testRemoteCancellationDoesNotKickForAnAlreadyEarlierOwnerWake() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let first = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 200, clock: clock, counter: 0, tolerance: .strict, cookie: 2))
      var hardware = RemoteFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 100, changed: true, uncertain: false))

      let result = lane.cancelAndRemoteNeed(first, clock: clock, counter: 0)

      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.need, DeepRemoteComparatorNeed(action: .none, uncertain: false))
    }
  }

  func testRefusedRemoteMutationCarriesNoEvidence() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let key = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 100, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      XCTAssertTrue(lane.cancel(key, clock: clock, counter: 0))

      let result = lane.cancelAndRemoteNeed(key, clock: clock, counter: 0)

      XCTAssertFalse(result.mutation)
      XCTAssertNil(result.need)
    }
  }

  func testRemoteRearmAndPeriodicFormsUseTheSameSerializedEvidence() throws {
    try withLane(wakesSystem: true) { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      let oneShot = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      var hardware = RemoteFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 1_000, changed: true, uncertain: false))

      let rearmed = lane.rearmAndRemoteNeed(
        oneShot, deadline: 700, clock: clock, counter: 0, tolerance: .strict)
      XCTAssertTrue(rearmed.mutation)
      XCTAssertEqual(
        rearmed.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 700, programmed: 1_000), uncertain: false))

      _ = lane.replanComparator(clock: clock, hardware: &hardware)
      let periodic = lane.rearmPeriodicAndRemoteNeed(
        oneShot, first: 900, period: 400, clock: clock, counter: 0, tolerance: .strict)
      XCTAssertTrue(periodic.mutation)
      XCTAssertEqual(periodic.need?.action, DeepRemoteComparatorAction.none)

      let marked = lane.setWakeSourceAndRemoteNeed(oneShot, true, clock: clock, counter: 0)
      XCTAssertTrue(marked.mutation)
      XCTAssertEqual(marked.need?.action, DeepRemoteComparatorAction.none)

      let armedPeriodic = lane.armPeriodicAndRemoteNeed(
        on: .monotonic, first: 600, period: 300, clock: clock, counter: 0,
        tolerance: .strict, cookie: 2)
      XCTAssertNotNil(armedPeriodic.mutation)
      XCTAssertEqual(
        armedPeriodic.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 600, programmed: 700), uncertain: false))
    }
  }

  func testRemoteExternalPublicationAndWithdrawalKeepTheirExactEvidence() throws {
    try withLane { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      XCTAssertNotNil(
        lane.arm(on: .boot, deadline: 1_000, clock: clock, counter: 0, tolerance: .strict, cookie: 1))
      var hardware = RemoteFakeHardware()
      XCTAssertEqual(
        lane.replanComparator(clock: clock, hardware: &hardware),
        .armed(counter: 1_000, changed: true, uncertain: false))
      let source = try XCTUnwrap(lane.registerDeadlineSource(token: 30, domain: .boot))

      let published = lane.publishDeadlineSourceAndRemoteNeed(
        source, publication: .windowEnd(500), clock: clock, counter: 0)
      XCTAssertTrue(published.mutation)
      XCTAssertEqual(
        published.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 500, programmed: 1_000), uncertain: false))

      let withdrawn = lane.unregisterDeadlineSourceAndRemoteNeed(source, clock: clock, counter: 0)
      XCTAssertTrue(withdrawn.mutation)
      XCTAssertEqual(withdrawn.need, DeepRemoteComparatorNeed(action: .none, uncertain: false))

      let dead = lane.publishDeadlineSourceAndRemoteNeed(
        source, publication: .windowEnd(400), clock: clock, counter: 0)
      XCTAssertFalse(dead.mutation)
      XCTAssertNil(dead.need)
    }
  }

  /// The composite's evidence half remains a center-root and compare-word
  /// check at a full center: mutation cost does not become a scan of the
  /// sources or timer slots behind them.
  func testRemotePublicationBenchmarkAtFullCenter() throws {
    try withLane(centerCapacity: 130) { lane in
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      for token in 10..<130 {
        let source = try XCTUnwrap(
          lane.registerDeadlineSource(token: UInt64(token), domain: .boot))
        XCTAssertTrue(lane.publishDeadlineSource(source, publication: .windowEnd(10_000)))
      }
      let published = try XCTUnwrap(lane.registerDeadlineSource(token: 200, domain: .boot))
      withUnsafeMutablePointer(to: &lane) { lanePointer in
        measure {
          for _ in 0..<1_024 {
            let result = lanePointer.pointee.publishDeadlineSourceAndRemoteNeed(
              published, publication: .windowEnd(500), clock: clock, counter: 0)
            XCTAssertTrue(result.mutation)
            XCTAssertEqual(result.need?.action, .program(counter: 500))
          }
        }
      }
    }
  }

}
