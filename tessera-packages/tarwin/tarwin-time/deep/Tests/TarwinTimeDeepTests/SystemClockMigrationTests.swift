import TarwinTime
import TarwinTimeDeep
import XCTest

private final class SystemClockMigrationLaneBox {
  var lane: DeepTimerLane

  init?(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>,
    identities: DeepTimerLaneIdentities
  ) {
    guard let bound = unsafe DeepTimerLane(
      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
      centerStorage: centerStorage, identities: identities, wakesSystem: true)
    else { return nil }
    lane = consume bound
  }
}

private func withSystemClockMigrationLanes<Result>(
  centerCapacity: Int = 8,
  _ body: (inout DeepTimerLane, inout DeepTimerLane) throws -> Result
) throws -> Result {
  var sourceMonotonic = Array(repeating: TimerSlot(), count: 1)
  var sourceBoot = Array(repeating: TimerSlot(), count: 1)
  var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: centerCapacity)
  var destinationMonotonic = Array(repeating: TimerSlot(), count: 1)
  var destinationBoot = Array(repeating: TimerSlot(), count: 1)
  var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: centerCapacity)
  return try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
    try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
      try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
        try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
          try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
            try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
              let sourceIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                monotonicQueue: 11, bootQueue: 22, center: 33))
              let destinationIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                monotonicQueue: 44, bootQueue: 55, center: 66))
              let sourceBox = try XCTUnwrap(SystemClockMigrationLaneBox(
                monotonicStorage: sourceMonotonicStorage,
                bootStorage: sourceBootStorage,
                centerStorage: sourceCenterStorage,
                identities: sourceIdentities))
              let destinationBox = try XCTUnwrap(SystemClockMigrationLaneBox(
                monotonicStorage: destinationMonotonicStorage,
                bootStorage: destinationBootStorage,
                centerStorage: destinationCenterStorage,
                identities: destinationIdentities))
              return try body(&sourceBox.lane, &destinationBox.lane)
            }
          }
        }
      }
    }
  }
}

private final class SystemClockMigrationInterruptRecorder {
  var events: [String] = []
  let ticket: UInt64 = 73

  func mask() -> UInt64 {
    events.append("mask")
    return ticket
  }

  func restore(_ ticket: UInt64) {
    events.append("restore(\(ticket))")
  }
}

private struct SystemClockMigrationHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var programs = 0
  var recorder: SystemClockMigrationInterruptRecorder?

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    programs += 1
    recorder?.events.append("program(\(counter))")
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    recorder?.events.append("cancel")
  }
}

final class DeepSystemClockMigrationTests: XCTestCase {
  /// Foreign-CPU system-clock migration moves exact Monotonic ownership,
  /// republishes both centers and returns both owner kick decisions. The
  /// source's existing earlier program makes its remaining later deadline
  /// harmless; the empty destination needs the migrated window.
  func testRemoteMigrationCarriesSourceAndDestinationKickEvidence() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 4)
    var destinationSlots = Array(repeating: TimerSlot(), count: 4)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 501, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 502, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 501, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 502, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          let first = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .interactive, slack: 10, cookie: 21))
          _ = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 300, at: now, tolerance: .strict, cookie: 22))
          var hardware = OfflineHardware()
          let publication = deepSystemClockQueuePublication(
            queue: sourceBox.queue, domain: .monotonic, clock: clock, counter: 0)
          _ = sourceLane.publishDeadlineSourceAndReplan(
            sourceKey, publication: publication, clock: clock, hardware: &hardware)
          XCTAssertEqual(hardware.programmed, 210)
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 501, destinationQueueIdentity: 502))

          let migrated = unsafe plan.migrateAndRemoteNeed(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
          XCTAssertEqual(
            migrated.sourceNeed,
            DeepRemoteComparatorNeed(action: .none, uncertain: false))
          XCTAssertEqual(
            migrated.destinationNeed,
            DeepRemoteComparatorNeed(action: .program(counter: 210), uncertain: false))
          XCTAssertEqual(entries[0].source.timer, first)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 1)
        }
      }
    }
  }

  /// A registration-domain or queue-clock mismatch fails before destructive
  /// export rather than reinterpreting a Monotonic deadline as Boot time.
  func testMigrationValidationFailureIsNondestructive() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 511, domain: .boot))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 512, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 511, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 512, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .strict, cookie: 31))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 511, destinationQueueIdentity: 512))

          let migrated = unsafe plan.migrateAndRemoteNeed(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          XCTAssertNil(migrated.sourceNeed)
          XCTAssertNil(migrated.destinationNeed)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }

  /// Zero is never a queue identity, so a migration binding cannot be
  /// constructed without positive ownership evidence for both exact queues.
  func testZeroQueueIdentityCannotConstructMigrationPlan() throws {
    try withSystemClockMigrationLanes { sourceLane, destinationLane in
      let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
        token: 501, domain: .monotonic))
      let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
        token: 502, domain: .monotonic))
      XCTAssertNil(DeepSystemClockMigrationPlan(
        domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
        sourceQueueIdentity: 0, destinationQueueIdentity: 502))
      XCTAssertNil(DeepSystemClockMigrationPlan(
        domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
        sourceQueueIdentity: 501, destinationQueueIdentity: 0))
    }
  }

  /// A live registration whose token does not agree with the presented
  /// queue's construction identity is not migration evidence. The refusal is
  /// before destructive export even though the clock domains all match.
  func testMigrationRegistrationTokenMismatchIsNondestructive() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 531, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 532, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 999, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 532, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .strict, cookie: 41))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 531, destinationQueueIdentity: 532))

          let migrated = unsafe plan.migrateAndRemoteNeed(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }

  /// Binding one queue identity and presenting another same-clock queue is
  /// equally nondestructive: matching timer-domain bits are not ownership.
  func testMigrationQueueIdentityMismatchIsNondestructive() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 541, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 542, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 541, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 542, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .strict, cookie: 51))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 999, destinationQueueIdentity: 542))

          let migrated = unsafe plan.migrateAndRemoteNeed(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }

  /// Destination-owner migration moves exact ownership, republishes both
  /// centers and programs the destination comparator before returning. The
  /// migrated earliest window wins over the destination's later timer; the
  /// source lane's hardware is not touched by this form.
  func testDestinationMigrationRepublishesAndProgramsBeforeReturn() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 4)
    var destinationSlots = Array(repeating: TimerSlot(), count: 4)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 551, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 552, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 551, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 552, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          let first = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .interactive, slack: 10, cookie: 61))
          _ = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 300, at: now, tolerance: .strict, cookie: 62))
          _ = try XCTUnwrap(destinationBox.queue.arm(
            deadline: 500, at: now, tolerance: .strict, cookie: 63))
          _ = destinationLane.publishDeadlineSource(
            destinationKey,
            publication: deepSystemClockQueuePublication(
              queue: destinationBox.queue, domain: .monotonic, clock: clock, counter: 0))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 551, destinationQueueIdentity: 552))
          var hardware = SystemClockMigrationHardware()

          let migrated = unsafe plan.migrateAndReplan(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries)

          XCTAssertEqual(
            migrated.mutation,
            DeepTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
          XCTAssertEqual(
            migrated.comparator,
            .armed(counter: 210, changed: true, uncertain: false))
          XCTAssertEqual(hardware.programmed, 210)
          XCTAssertEqual(hardware.programs, 1)
          XCTAssertEqual(entries[0].source.timer, first)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 2)
        }
      }
    }
  }

  /// A validation refusal cannot move ownership, but the serialized
  /// destination-owner pass still repairs comparator state already proven by
  /// the destination center. Here the destination lane deliberately loses
  /// its hardware belief after publication; wrong source-token evidence does
  /// not hide that repair.
  func testDestinationMigrationRefusalStillRepairsUnchangedDestinationCenter() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 561, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 562, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 999, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 562, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .strict, cookie: 71))
          XCTAssertNotNil(destinationBox.queue.arm(
            deadline: 500, at: now, tolerance: .strict, cookie: 72))
          _ = destinationLane.publishDeadlineSource(
            destinationKey,
            publication: deepSystemClockQueuePublication(
              queue: destinationBox.queue, domain: .monotonic, clock: clock, counter: 0))
          destinationLane.noteComparatorHardwareLost()
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 561, destinationQueueIdentity: 562))
          var hardware = SystemClockMigrationHardware()

          let migrated = unsafe plan.migrateAndReplan(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries)

          XCTAssertEqual(
            migrated.mutation,
            DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          XCTAssertEqual(
            migrated.comparator,
            .armed(counter: 500, changed: true, uncertain: false))
          XCTAssertEqual(hardware.programmed, 500)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 1)
        }
      }
    }
  }

  /// The interrupt-safe destination-owner form masks before validation or
  /// migration and restores the exact caller ticket only after the
  /// comparator program. Foreign-owner migration remains the separate remote
  /// evidence operation because this mask cannot own the source CPU.
  func testInterruptDestinationMigrationRestoresOnlyAfterComparatorProgramming() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 571, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 572, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 571, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 572, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 180, at: now, tolerance: .strict, cookie: 81))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 571, destinationQueueIdentity: 572))
          let recorder = SystemClockMigrationInterruptRecorder()
          var hardware = SystemClockMigrationHardware()
          hardware.recorder = recorder

          let migrated = unsafe plan.migrateAndReplanInterrupts(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries,
            mask: recorder.mask, restore: recorder.restore)

          XCTAssertEqual(migrated.mutation.moved, 1)
          XCTAssertEqual(recorder.events, ["mask", "program(180)", "restore(73)"])
        }
      }
    }
  }

  /// Source-owner migration moves exact ownership, republishes both centers,
  /// retires the source comparator's stale exported deadline before returning
  /// and carries the foreign destination owner's kick evidence. The source's
  /// remaining later timer is the program the source CPU owns after the move.
  func testSourceMigrationRepublishesProgramsAndCarriesDestinationKick() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 4)
    var destinationSlots = Array(repeating: TimerSlot(), count: 4)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 581, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 582, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 581, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 582, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          let first = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 200, at: now, tolerance: .interactive, slack: 10, cookie: 91))
          _ = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 300, at: now, tolerance: .strict, cookie: 92))
          var hardware = SystemClockMigrationHardware()
          _ = sourceLane.publishDeadlineSourceAndReplan(
            sourceKey,
            publication: deepSystemClockQueuePublication(
              queue: sourceBox.queue, domain: .monotonic, clock: clock, counter: 0),
            clock: clock, hardware: &hardware)
          XCTAssertEqual(hardware.programmed, 210)
          hardware.programs = 0
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 581, destinationQueueIdentity: 582))

          let migrated = unsafe plan.migrateAndReplanSource(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 1, remaining: 1, refused: false))
          XCTAssertEqual(
            migrated.comparator,
            .armed(counter: 300, changed: true, uncertain: false))
          XCTAssertEqual(
            migrated.destinationNeed,
            DeepRemoteComparatorNeed(action: .program(counter: 210), uncertain: false))
          XCTAssertEqual(hardware.programmed, 300)
          XCTAssertEqual(hardware.programs, 1)
          XCTAssertEqual(entries[0].source.timer, first)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 1)
        }
      }
    }
  }

  /// A validation refusal cannot move ownership, but the serialized
  /// source-owner pass still repairs comparator state already proven by the
  /// source center. The foreign destination receives no kick evidence because
  /// its center never changed.
  func testSourceMigrationRefusalStillRepairsUnchangedSourceCenter() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 591, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 592, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 999, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 592, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 300, at: now, tolerance: .strict, cookie: 101))
          _ = sourceLane.publishDeadlineSource(
            sourceKey,
            publication: deepSystemClockQueuePublication(
              queue: sourceBox.queue, domain: .monotonic, clock: clock, counter: 0))
          sourceLane.noteComparatorHardwareLost()
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 591, destinationQueueIdentity: 592))
          var hardware = SystemClockMigrationHardware()

          let migrated = unsafe plan.migrateAndReplanSource(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries)

          XCTAssertEqual(
            migrated.batch,
            DeepTimerMigrationBatch(moved: 0, remaining: 1, refused: true))
          XCTAssertEqual(
            migrated.comparator,
            .armed(counter: 300, changed: true, uncertain: false))
          XCTAssertNil(migrated.destinationNeed)
          XCTAssertEqual(hardware.programmed, 300)
          XCTAssertEqual(sourceBox.queue.count, 1)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }

  /// The interrupt-safe source-owner form masks before validation or
  /// migration and restores the exact caller ticket only after the source
  /// comparator program. Destination kick evidence is sampled inside the same
  /// masked interval rather than after serialization has been dropped.
  func testInterruptSourceMigrationRestoresOnlyAfterComparatorProgramming() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 601, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 602, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 601, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 602, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 180, at: now, tolerance: .strict, cookie: 111))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 300, at: now, tolerance: .strict, cookie: 112))
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
          defer { entries.deallocate() }
          let plan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 601, destinationQueueIdentity: 602))
          let recorder = SystemClockMigrationInterruptRecorder()
          var hardware = SystemClockMigrationHardware()
          hardware.recorder = recorder

          let migrated = unsafe plan.migrateAndReplanSourceInterrupts(
            sourceQueue: &sourceBox.queue,
            destinationQueue: &destinationBox.queue,
            sourceLane: &sourceLane,
            destinationLane: &destinationLane,
            clock: clock, counter: 0, hardware: &hardware, output: entries,
            mask: recorder.mask, restore: recorder.restore)

          XCTAssertEqual(migrated.batch.moved, 1)
          XCTAssertEqual(
            migrated.destinationNeed,
            DeepRemoteComparatorNeed(action: .program(counter: 180), uncertain: false))
          XCTAssertEqual(recorder.events, ["mask", "program(300)", "restore(73)"])
        }
      }
    }
  }

  /// Foreign-CPU migration of a full system-clock queue is bulk heap motion
  /// plus two fixed-center evidence samples. Each measured round moves 1,024
  /// exact timers in both directions, proving the evidence path does not
  /// scan unrelated lane or queue capacity.
  func testSystemClockRemoteMigrationBenchmark() throws {
    var sourceSlots = Array(repeating: TimerSlot(), count: 1_024)
    var destinationSlots = Array(repeating: TimerSlot(), count: 1_024)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        try withSystemClockMigrationLanes { sourceLane, destinationLane in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 521, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 522, domain: .monotonic))
          let sourceKey = try XCTUnwrap(sourceLane.registerDeadlineSource(
            token: 521, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destinationLane.registerDeadlineSource(
            token: 522, domain: .monotonic))
          let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
          let now = try XCTUnwrap(clock.read(counter: 0))
          for index in 0..<1_024 {
            XCTAssertNotNil(sourceBox.queue.arm(
              deadline: 10_000 + UInt64(index) * 7,
              at: now, tolerance: .strict, cookie: UInt64(index + 1)))
          }
          let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(
            capacity: 1_024)
          defer { entries.deallocate() }
          let forwardPlan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 521, destinationQueueIdentity: 522))
          let backwardPlan = try XCTUnwrap(DeepSystemClockMigrationPlan(
            domain: .monotonic, sourceKey: destinationKey, destinationKey: sourceKey,
            sourceQueueIdentity: 522, destinationQueueIdentity: 521))
          withUnsafeMutablePointer(to: &sourceLane) { sourceLanePointer in
            withUnsafeMutablePointer(to: &destinationLane) { destinationLanePointer in
              measure {
                let forward = unsafe forwardPlan.migrateAndRemoteNeed(
                  sourceQueue: &sourceBox.queue,
                  destinationQueue: &destinationBox.queue,
                  sourceLane: &sourceLanePointer.pointee,
                  destinationLane: &destinationLanePointer.pointee,
                  clock: clock, counter: 0, output: entries)
                let backward = unsafe backwardPlan.migrateAndRemoteNeed(
                  sourceQueue: &destinationBox.queue,
                  destinationQueue: &sourceBox.queue,
                  sourceLane: &destinationLanePointer.pointee,
                  destinationLane: &sourceLanePointer.pointee,
                  clock: clock, counter: 0, output: entries)
                XCTAssertEqual(forward.batch.moved, 1_024)
                XCTAssertEqual(backward.batch.moved, 1_024)
              }
            }
          }
          XCTAssertEqual(sourceBox.queue.count, 1_024)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }
}
