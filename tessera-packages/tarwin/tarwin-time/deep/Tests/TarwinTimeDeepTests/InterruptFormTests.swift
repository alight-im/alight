import TarwinTime
import TarwinTimeDeep
import XCTest

/// Ordering evidence shared by the mask/restore pair and the hardware
/// double. The event log is the exact sequence a same-CPU interrupt
/// discipline must produce: one mask before any lane mutation or hardware
/// access, the comparator program inside the masked section, and one
/// restore of the exact ticket after everything else.
private final class InterruptRecorder {
  var events: [String] = []
  let ticket: UInt64 = 77

  func mask() -> UInt64 {
    events.append("mask")
    return ticket
  }

  func restore(_ ticket: UInt64) {
    events.append("restore(\(ticket))")
  }
}

private struct RecordingHardware: DeepDeadlineTimerHardware {
  let recorder: InterruptRecorder
  var counter: UInt64 = 0
  var refuses = false

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    guard !refuses else {
      recorder.events.append("refuse(\(counter))")
      return false
    }
    recorder.events.append("program(\(counter))")
    return true
  }

  mutating func cancelDeadline() {
    recorder.events.append("disarm")
  }
}

final class DeepTimerInterruptFormTests: XCTestCase {
  private func withLane<Result>(
    identityBase: UInt64 = 11, capacity: Int = 16, centerCapacity: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: capacity)
    var bootSlots = Array(repeating: TimerSlot(), count: capacity)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: centerCapacity)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: identityBase, bootQueue: identityBase + 11,
            center: identityBase + 22),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  private func withQueue<Result>(
    identity: UInt64 = 77, capacity: Int = 8,
    _ body: (inout DeepUTCTimerQueue) throws -> Result
  ) throws -> Result {
    var slots = Array(repeating: TimerSlot(), count: capacity)
    return try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = DeepUTCTimerQueue(
        storage: storage, identity: identity, wakesSystem: true)
      else {
        XCTFail("UTC queue refused valid fixed storage")
        throw XCTSkip("queue construction failed")
      }
      return try body(&queue)
    }
  }

  private func clock() throws -> SystemClocks {
    try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
  }

  private func utcClock() throws -> SystemClocks {
    try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0, utc: 10_000))
  }

  func testArmAndReplanInterruptsMasksAcrossMutationAndProgram() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let result = lane.armAndReplanInterrupts(
        on: .monotonic, deadline: 100, clock: try clock(), counter: 0,
        hardware: &hardware, tolerance: .strict, cookie: 5,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertNotNil(result.mutation)
      XCTAssertEqual(result.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(100)", "restore(77)"])
    }
  }

  func testRefusedRearmStillRestoresExactlyOnceWithoutTouchingHardware() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let foreign = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 200, clock: try clock(), counter: 0,
          tolerance: .strict, cookie: 1))
      let wrongDomain = DeepTimerKey(domain: .monotonic, timer: foreign.timer)
      let result = lane.rearmAndReplanInterrupts(
        wrongDomain, deadline: 300, clock: try clock(), counter: 0,
        hardware: &hardware, tolerance: .strict,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertFalse(result.mutation)
      XCTAssertNil(result.comparator)
      XCTAssertEqual(recorder.events, ["mask", "restore(77)"])
    }
  }

  func testCancelOfEarliestReprogramsToTheNextWindowInsideTheMask() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let clock = try clock()
      let earliest = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1))
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 250, clock: clock, counter: 0,
          tolerance: .strict, cookie: 2))
      let result = lane.cancelAndReplanInterrupts(
        earliest, clock: clock, counter: 0, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .armed(counter: 250, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(250)", "restore(77)"])
    }
  }

  func testLaneWakeMarkRepairsTheComparatorInsideTheMask() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let clock = try clock()
      let key = try XCTUnwrap(
        lane.arm(on: .boot, deadline: 300, clock: clock, counter: 0,
          tolerance: .strict, cookie: 1))
      let result = lane.setWakeSourceAndReplanInterrupts(
        key, true, clock: clock, counter: 0, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertTrue(result.mutation)
      XCTAssertEqual(result.comparator, .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(77)"])

      recorder.events.removeAll()
      let wrongDomain = DeepTimerKey(domain: .monotonic, timer: key.timer)
      let refused = lane.setWakeSourceAndReplanInterrupts(
        wrongDomain, false, clock: clock, counter: 0, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertFalse(refused.mutation)
      XCTAssertNil(refused.comparator)
      XCTAssertEqual(recorder.events, ["mask", "restore(77)"])
    }
  }

  func testPeriodicAndSourcePublicationFormsKeepTheSameMaskingContract() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let clock = try clock()
      let periodic = lane.armPeriodicAndReplanInterrupts(
        on: .boot, first: 400, period: 100, clock: clock, counter: 0,
        hardware: &hardware, tolerance: .strict, cookie: 9,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertNotNil(periodic.mutation)
      XCTAssertEqual(recorder.events, ["mask", "program(400)", "restore(77)"])

      recorder.events.removeAll()
      let source = try XCTUnwrap(lane.registerDeadlineSource(token: 9, domain: .monotonic))
      let published = lane.publishDeadlineSourceAndReplanInterrupts(
        source, publication: .windowEnd(300), clock: clock, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertTrue(published.mutation)
      XCTAssertEqual(published.comparator, .armed(counter: 300, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(77)"])

      recorder.events.removeAll()
      let withdrawn = lane.unregisterDeadlineSourceAndReplanInterrupts(
        source, clock: clock, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertTrue(withdrawn.mutation)
      XCTAssertEqual(withdrawn.comparator, .armed(counter: 400, changed: true, uncertain: false))
      XCTAssertEqual(recorder.events, ["mask", "program(400)", "restore(77)"])
    }
  }

  func testReplanRefreshDrainAndDisarmFormsRestoreTheirExactTicket() throws {
    try withLane { lane in
      let recorder = InterruptRecorder()
      var hardware = RecordingHardware(recorder: recorder)
      let clock = try clock()
      _ = try XCTUnwrap(
        lane.arm(on: .monotonic, deadline: 100, clock: clock, counter: 0,
          tolerance: .strict, cookie: 4))

      var expirations = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 2)
      hardware.counter = 100
      let drained = expirations.withUnsafeMutableBufferPointer { output in
        lane.takeExpirationBatchInterrupts(
          clock: clock, counter: 100, into: output,
          mask: recorder.mask, restore: recorder.restore)
      }
      XCTAssertEqual(drained, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 4)
      XCTAssertEqual(recorder.events, ["mask", "restore(77)"])

      recorder.events.removeAll()
      XCTAssertTrue(
        lane.refreshPublicationsInterrupts(
          clock: clock, counter: 100,
          mask: recorder.mask, restore: recorder.restore))
      XCTAssertEqual(recorder.events, ["mask", "restore(77)"])

      recorder.events.removeAll()
      _ = lane.replanComparatorInterrupts(
        clock: clock, hardware: &hardware,
        mask: recorder.mask, restore: recorder.restore)
      XCTAssertEqual(recorder.events.last, "restore(77)")
      XCTAssertEqual(recorder.events.first, "mask")

      recorder.events.removeAll()
      _ = lane.disarmComparatorInterrupts(
        hardware: &hardware, mask: recorder.mask, restore: recorder.restore)
      XCTAssertEqual(recorder.events.last, "restore(77)")
      XCTAssertEqual(recorder.events.first, "mask")
    }
  }

  func testLaneMigrationInterruptFormCoversTheWholeBatch() throws {
    var sourceMonotonic = Array(repeating: TimerSlot(), count: 8)
    var sourceBoot = Array(repeating: TimerSlot(), count: 8)
    var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationMonotonic = Array(repeating: TimerSlot(), count: 8)
    var destinationBoot = Array(repeating: TimerSlot(), count: 8)
    var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
      try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
        try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
          try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
            try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
              try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                guard var source = DeepTimerLane(
                  monotonicStorage: sourceMonotonicStorage, bootStorage: sourceBootStorage,
                  centerStorage: sourceCenterStorage,
                  identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
                  wakesSystem: true),
                  var destination = DeepTimerLane(
                    monotonicStorage: destinationMonotonicStorage,
                    bootStorage: destinationBootStorage,
                    centerStorage: destinationCenterStorage,
                    identities: DeepTimerLaneIdentities(monotonicQueue: 44, bootQueue: 55, center: 66)!,
                    wakesSystem: true)
                else {
                  XCTFail("lane pair refused valid fixed storage")
                  throw XCTSkip("lane construction failed")
                }
                let clock = try clock()
                _ = try XCTUnwrap(
                  source.arm(on: .monotonic, deadline: 500, clock: clock, counter: 0,
                    tolerance: .strict, cookie: 31))
                let recorder = InterruptRecorder()
                var hardware = RecordingHardware(recorder: recorder)
                let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 4)
                defer { entries.deallocate() }
                let batch = unsafe destination.migrateTimersAndReplanInterrupts(
                  from: &source, clock: clock, counter: 0, hardware: &hardware,
                  into: entries, mask: recorder.mask, restore: recorder.restore)
                XCTAssertEqual(batch.mutation.moved, 1)
                XCTAssertTrue(batch.mutation.complete)
                XCTAssertEqual(entries[0].cookie, 31)
                XCTAssertEqual(source.timerCount, 0)
                XCTAssertEqual(destination.timerCount, 1)
                XCTAssertEqual(recorder.events.first, "mask")
                XCTAssertEqual(recorder.events.last, "restore(77)")
              }
            }
          }
        }
      }
    }
  }

  func testLaneSourceMigrationInterruptFormCoversRepairAndKickEvidence() throws {
    var sourceMonotonic = Array(repeating: TimerSlot(), count: 8)
    var sourceBoot = Array(repeating: TimerSlot(), count: 8)
    var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationMonotonic = Array(repeating: TimerSlot(), count: 8)
    var destinationBoot = Array(repeating: TimerSlot(), count: 8)
    var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
      try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
        try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
          try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
            try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
              try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                guard var source = DeepTimerLane(
                  monotonicStorage: sourceMonotonicStorage, bootStorage: sourceBootStorage,
                  centerStorage: sourceCenterStorage,
                  identities: DeepTimerLaneIdentities(monotonicQueue: 11, bootQueue: 22, center: 33)!,
                  wakesSystem: true),
                  var destination = DeepTimerLane(
                    monotonicStorage: destinationMonotonicStorage,
                    bootStorage: destinationBootStorage,
                    centerStorage: destinationCenterStorage,
                    identities: DeepTimerLaneIdentities(monotonicQueue: 44, bootQueue: 55, center: 66)!,
                    wakesSystem: true)
                else {
                  XCTFail("lane pair refused valid fixed storage")
                  throw XCTSkip("lane construction failed")
                }
                let clock = try clock()
                _ = try XCTUnwrap(
                  source.arm(on: .monotonic, deadline: 180, clock: clock, counter: 0,
                    tolerance: .strict, cookie: 32))
                _ = try XCTUnwrap(
                  source.arm(on: .monotonic, deadline: 300, clock: clock, counter: 0,
                    tolerance: .strict, cookie: 33))
                let recorder = InterruptRecorder()
                var hardware = RecordingHardware(recorder: recorder)
                let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
                defer { entries.deallocate() }
                let migrated = unsafe destination.migrateTimersAndReplanSourceInterrupts(
                  from: &source, clock: clock, counter: 0, hardware: &hardware,
                  into: entries, mask: recorder.mask, restore: recorder.restore)
                XCTAssertEqual(migrated.batch.moved, 1)
                XCTAssertEqual(
                  migrated.destinationNeed,
                  DeepRemoteComparatorNeed(action: .program(counter: 180), uncertain: false))
                XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(77)"])
              }
            }
          }
        }
      }
    }
  }

  func testUTCArmCompositionProjectsAndProgramsInOneOperation() throws {
    try withLane { lane in
      try withQueue { queue in
        let recorder = InterruptRecorder()
        var hardware = RecordingHardware(recorder: recorder)
        let clock = try utcClock()
        let key = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let result = queue.armAndReplanInterrupts(
          into: &lane, key: key, deadlineUTC: 10_100, clock: clock, counter: 0,
          hardware: &hardware, tolerance: .strict, cookie: 8,
          mask: recorder.mask, restore: recorder.restore)
        XCTAssertNotNil(result.mutation)
        XCTAssertEqual(result.comparator, .armed(counter: 100, changed: true, uncertain: false))
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(recorder.events, ["mask", "program(100)", "restore(77)"])
      }
    }
  }

  func testUTCSourceMigrationInterruptFormCoversRepairAndKickEvidence() throws {
    try withLane(identityBase: 11) { sourceLane in
      try withLane(identityBase: 44) { destinationLane in
        try withQueue(identity: 71) { sourceQueue in
          try withQueue(identity: 72) { destinationQueue in
            let recorder = InterruptRecorder()
            var hardware = RecordingHardware(recorder: recorder)
            let clock = try utcClock()
            let sourceKey = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationKey = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            XCTAssertNotNil(sourceQueue.arm(
              deadlineUTC: 10_100, clock: clock, counter: 0,
              tolerance: .interactive, slack: 10, cookie: 41))
            XCTAssertNotNil(sourceQueue.arm(
              deadlineUTC: 10_300, clock: clock, counter: 0,
              tolerance: .strict, cookie: 42))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let migrated = unsafe destinationQueue.migrateTimersAndReplanSourceInterrupts(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceKey,
              into: &destinationLane, key: destinationKey,
              clock: clock, counter: 0, hardware: &hardware,
              output: entries, mask: recorder.mask, restore: recorder.restore)

            XCTAssertEqual(migrated.batch.moved, 1)
            XCTAssertEqual(
              migrated.destinationNeed,
              DeepRemoteComparatorNeed(action: .program(counter: 110), uncertain: false))
            XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(77)"])
          }
        }
      }
    }
  }

  /// The interrupt-safe UTC destination-owner form masks registration
  /// validation, ownership transfer, both Boot republications and the
  /// destination comparator program as one interval.
  func testUTCDestinationMigrationInterruptFormCoversRepair() throws {
    try withLane(identityBase: 11) { sourceLane in
      try withLane(identityBase: 44) { destinationLane in
        try withQueue(identity: 71) { sourceQueue in
          try withQueue(identity: 72) { destinationQueue in
            let recorder = InterruptRecorder()
            var hardware = RecordingHardware(recorder: recorder)
            let clock = try utcClock()
            let sourceKey = try XCTUnwrap(
              sourceLane.registerDeadlineSource(token: 71, domain: .boot))
            let destinationKey = try XCTUnwrap(
              destinationLane.registerDeadlineSource(token: 72, domain: .boot))
            XCTAssertNotNil(sourceQueue.arm(
              deadlineUTC: 10_100, clock: clock, counter: 0,
              tolerance: .interactive, slack: 10, cookie: 43))
            XCTAssertNotNil(sourceQueue.arm(
              deadlineUTC: 10_300, clock: clock, counter: 0,
              tolerance: .strict, cookie: 44))
            let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: 1)
            defer { entries.deallocate() }

            let migrated = unsafe destinationQueue.migrateTimersAndReplanInterrupts(
              from: &sourceQueue,
              sourceLane: &sourceLane, sourceKey: sourceKey,
              into: &destinationLane, key: destinationKey,
              clock: clock, counter: 0, hardware: &hardware,
              output: entries, mask: recorder.mask, restore: recorder.restore)

            XCTAssertEqual(
              migrated.mutation,
              DeepUTCTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
            XCTAssertEqual(
              migrated.comparator, .armed(counter: 110, changed: true, uncertain: false))
            XCTAssertEqual(recorder.events, ["mask", "program(110)", "restore(77)"])
          }
        }
      }
    }
  }

  func testUTCCompositionRefusesAWrongDomainKeyBeforeMutating() throws {
    try withLane { lane in
      try withQueue { queue in
        var hardware = RecordingHardware(recorder: InterruptRecorder())
        let clock = try utcClock()
        let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 6, domain: .monotonic))
        let result = queue.armAndReplan(
          into: &lane, key: wrong, deadlineUTC: 10_100, clock: clock, counter: 0,
          hardware: &hardware, tolerance: .strict, cookie: 8)
        XCTAssertNil(result.mutation)
        XCTAssertNil(result.comparator)
        XCTAssertEqual(queue.count, 0)
      }
    }
  }

  func testUTCCancelOfEarliestReprogramsToTheLaterDeadlineInsideTheMask() throws {
    try withLane { lane in
      try withQueue { queue in
        let recorder = InterruptRecorder()
        var hardware = RecordingHardware(recorder: recorder)
        let clock = try utcClock()
        let key = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let earliest = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 1))
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_400, clock: clock, counter: 0,
            tolerance: .strict, cookie: 2))
        _ = queue.publish(into: &lane, key: key, clock: clock, counter: 0)
        let result = queue.cancelAndReplanInterrupts(
          into: &lane, key: key, earliest, clock: clock, counter: 0,
          hardware: &hardware, mask: recorder.mask, restore: recorder.restore)
        XCTAssertTrue(result.mutation)
        XCTAssertEqual(result.comparator, .armed(counter: 400, changed: true, uncertain: false))
        XCTAssertEqual(recorder.events, ["mask", "program(400)", "restore(77)"])
      }
    }
  }

  func testUTCRearmCompositionReprogramsTheEarlierWindow() throws {
    try withLane { lane in
      try withQueue { queue in
        let recorder = InterruptRecorder()
        var hardware = RecordingHardware(recorder: recorder)
        let clock = try utcClock()
        let key = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let armed = try XCTUnwrap(
          queue.armAndReplan(
            into: &lane, key: key, deadlineUTC: 10_500, clock: clock, counter: 0,
            hardware: &hardware, tolerance: .strict, cookie: 3).mutation)
        recorder.events.removeAll()
        let result = queue.rearmAndReplanInterrupts(
          into: &lane, key: key, armed, deadlineUTC: 10_200, clock: clock, counter: 0,
          hardware: &hardware, tolerance: .strict,
          mask: recorder.mask, restore: recorder.restore)
        XCTAssertTrue(result.mutation)
        XCTAssertEqual(result.comparator, .armed(counter: 200, changed: true, uncertain: false))
        XCTAssertEqual(recorder.events, ["mask", "program(200)", "restore(77)"])
      }
    }
  }

  func testUTCWakeMarkRestoresOnlyAfterComparatorRepair() throws {
    try withLane { lane in
      try withQueue { queue in
        let recorder = InterruptRecorder()
        var hardware = RecordingHardware(recorder: recorder)
        let clock = try utcClock()
        let key = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let armed = try XCTUnwrap(
          queue.armAndReplan(
            into: &lane, key: key, deadlineUTC: 10_300, clock: clock, counter: 0,
            hardware: &hardware, tolerance: .strict, cookie: 9).mutation)
        recorder.events.removeAll()
        lane.noteComparatorHardwareLost()

        let result = queue.setWakeSourceAndReplanInterrupts(
          into: &lane, key: key, armed, true, clock: clock, counter: 0,
          hardware: &hardware, mask: recorder.mask, restore: recorder.restore)
        XCTAssertTrue(result.mutation)
        XCTAssertEqual(result.comparator, .armed(counter: 300, changed: true, uncertain: false))
        XCTAssertTrue(queue.isWakeSource(armed))
        XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(77)"])
      }
    }
  }

  func testUTCRefusedMutationInsideTheMaskStillRestores() throws {
    try withLane { lane in
      try withQueue { queue in
        let recorder = InterruptRecorder()
        var hardware = RecordingHardware(recorder: recorder)
        let clock = try utcClock()
        let key = try XCTUnwrap(lane.registerDeadlineSource(token: 77, domain: .boot))
        let live = try XCTUnwrap(
          queue.arm(deadlineUTC: 10_100, clock: clock, counter: 0,
            tolerance: .strict, cookie: 6))
        XCTAssertTrue(queue.cancel(live))
        let result = queue.cancelAndReplanInterrupts(
          into: &lane, key: key, live, clock: clock, counter: 0,
          hardware: &hardware, mask: recorder.mask, restore: recorder.restore)
        XCTAssertFalse(result.mutation)
        XCTAssertNil(result.comparator)
        XCTAssertEqual(recorder.events, ["mask", "restore(77)"])
      }
    }
  }
}
