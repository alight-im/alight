import TarwinTime
import Testing

private func at(_ boot: UInt64) -> SystemTime {
  SystemTime(monotonic: boot, boot: boot, utc: boot)
}

private struct QueuePair {
  var sourceStorage: [TimerSlot]
  var destinationStorage: [TimerSlot]
}

private func withQueuePair(
  sourceDomain: TimerDomain = .boot, destinationDomain: TimerDomain = .boot,
  sourceWake: Bool = false, destinationWake: Bool = false,
  sourceBinding: TimerClockBinding = .system, destinationBinding: TimerClockBinding = .system,
  destinationCount: Int = 8,
  _ body: (inout OneShotTimers, inout OneShotTimers) throws -> Void
) throws {
  var sourceSlots = Array(repeating: TimerSlot(), count: 8)
  var destinationSlots = Array(repeating: TimerSlot(), count: destinationCount)
  try sourceSlots.withUnsafeMutableBufferPointer { sourceBuffer in
    try destinationSlots.withUnsafeMutableBufferPointer { destinationBuffer in
      guard var source = OneShotTimers(
        storage: sourceBuffer, identity: 1, domain: sourceDomain,
        wakesSystem: sourceWake, clockBinding: sourceBinding),
        var destination = OneShotTimers(
          storage: destinationBuffer, identity: 2, domain: destinationDomain,
          wakesSystem: destinationWake, clockBinding: destinationBinding)
      else { Issue.record("queue pair refused"); return }
      try body(&source, &destination)
    }
  }
}

@Test func migrationPreservesExactArmingAndFiresInDestination() throws {
  try withQueuePair { source, destination in
    guard let key = source.arm(
      deadline: 500, at: at(0), tolerance: .standard, slack: 40, cookie: 11, wakeSource: nil)
    else { Issue.record("arm refused"); return }
    guard let peeked = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    #expect(peeked.key == key)
    #expect(peeked.cookie == 11)
    #expect(peeked.deadline == 500)
    #expect(peeked.windowEnd == 540)
    #expect(peeked.period == 0)
    #expect(peeked.wakeSource == false)
    // Peeking is evidence only: the queue still owns the timer.
    #expect(source.count == 1)
    #expect(source.peekEarliestForMigration() == peeked)

    #expect(destination.canAcceptMigration(peeked, from: source) == true)
    guard let record = source.takeEarliestForMigration() else { Issue.record("export empty"); return }
    #expect(source.count == 0)
    // The source key is cancellation evidence that died with the export.
    #expect(source.cancel(key) == false)
    guard let newKey = destination.armMigrated(record, from: source)
    else { Issue.record("import refused"); return }
    #expect(newKey != key)
    #expect(destination.count == 1)
    // A due check before the deadline cannot fire the migrated timer.
    #expect(destination.takeExpiration(at: at(499)) == nil)
    guard let fired = destination.takeExpiration(at: at(500)) else {
      Issue.record("migrated timer did not fire at its exact deadline"); return
    }
    #expect(fired.cookie == 11)
    #expect(fired.expirations == 1)
    #expect(fired.more == false)
    #expect(destination.count == 0)
  }
}

@Test func migratedPeriodicTimerKeepsExactPhaseAndSlackWidth() throws {
  try withQueuePair { source, destination in
    guard source.armPeriodic(
      first: 100, period: 30, at: at(0), tolerance: .strict, cookie: 12) != nil
    else { Issue.record("armPeriodic refused"); return }
    guard let record = source.takeEarliestForMigration() else { Issue.record("export empty"); return }
    #expect(record.period == 30)
    #expect(record.windowEnd == 100)
    guard destination.armMigrated(record, from: source) != nil
    else { Issue.record("import refused"); return }
    // The phase continues from first + n * period exactly: at 235 the expired
    // shots are 100, 130, 160, 190 and 220, and the timer remains armed for 250.
    guard let fired = destination.takeExpiration(at: at(235))
    else { Issue.record("no periodic packet"); return }
    #expect(fired.cookie == 12)
    #expect(fired.expirations == 5)
    #expect(fired.firedAt == 235)
    #expect(fired.more == true)
    #expect(destination.takeExpiration(at: at(249)) == nil)
    guard let next = destination.takeExpiration(at: at(250))
    else { Issue.record("phase did not continue at 250"); return }
    #expect(next.expirations == 1)
  }
}

@Test func migrationExportsTheEarliestDeadlineFirst() throws {
  try withQueuePair { source, destination in
    guard source.arm(deadline: 900, at: at(0), tolerance: .strict, cookie: 21) != nil,
      source.arm(deadline: 300, at: at(0), tolerance: .strict, cookie: 22) != nil,
      source.arm(deadline: 600, at: at(0), tolerance: .strict, cookie: 23) != nil
    else { Issue.record("arm refused"); return }
    var order: [UInt64] = []
    while let peeked = source.peekEarliestForMigration() {
      guard destination.canAcceptMigration(peeked, from: source),
        let record = source.takeEarliestForMigration(),
        destination.armMigrated(record, from: source) != nil
      else { Issue.record("migration step refused"); return }
      order.append(record.cookie)
    }
    #expect(order == [22, 23, 21])
    #expect(source.count == 0)
    #expect(destination.count == 3)
  }
}

@Test func mismatchedDomainsAndBindingsRefuseMigration() throws {
  try withQueuePair(
    sourceDomain: .boot, destinationDomain: .monotonic
  ) { source, destination in
    guard source.arm(deadline: 100, at: at(0), tolerance: .strict, cookie: 31) != nil
    else { Issue.record("arm refused"); return }
    guard let record = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    #expect(destination.canAcceptMigration(record, from: source) == false)
    #expect(destination.armMigrated(record, from: source) == nil)
    // Refusal is nondestructive: the source still owns and fires the timer.
    #expect(source.count == 1)
    #expect(source.takeExpiration(at: at(100))?.cookie == 31)
  }
  try withQueuePair(
    sourceDomain: .threadCpu, destinationDomain: .threadCpu,
    sourceBinding: .thread(7), destinationBinding: .thread(9)
  ) { source, destination in
    let cpuTime = at(0).withCPUTime(thread: 0)
    guard source.arm(deadline: 100, at: cpuTime, tolerance: .strict, cookie: 32) != nil
    else { Issue.record("arm refused"); return }
    guard let record = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    // Same domain but a different measured thread: deadlines would compare
    // against the wrong clock, so migration must refuse.
    #expect(destination.canAcceptMigration(record, from: source) == false)
    #expect(destination.armMigrated(record, from: source) == nil)
  }
  try withQueuePair(
    sourceDomain: .threadCpu, destinationDomain: .threadCpu,
    sourceBinding: .thread(7), destinationBinding: .thread(7)
  ) { source, destination in
    let cpuTime = at(0).withCPUTime(thread: 0)
    guard source.arm(deadline: 100, at: cpuTime, tolerance: .strict, cookie: 33) != nil
    else { Issue.record("arm refused"); return }
    guard let record = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    // The identical clock identity accepts: both queues measure one clock.
    #expect(destination.canAcceptMigration(record, from: source) == true)
  }
}

@Test func wakeIncapableDestinationRefusesWakeSourcesOnly() throws {
  try withQueuePair(sourceWake: true, destinationWake: false) { source, destination in
    guard source.arm(
      deadline: 100, at: at(0), tolerance: .strict, cookie: 41, wakeSource: true) != nil,
      source.arm(deadline: 200, at: at(0), tolerance: .strict, cookie: 42) != nil
    else { Issue.record("arm refused"); return }
    guard let wakeRecord = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    #expect(wakeRecord.wakeSource == true)
    #expect(destination.canAcceptMigration(wakeRecord, from: source) == false)
    // The unmarked timer is not a wake source, so the same destination takes it.
    guard source.cancel(wakeRecord.key) == true else { Issue.record("cancel refused"); return }
    guard let plainRecord = source.takeEarliestForMigration() else { Issue.record("export empty"); return }
    #expect(plainRecord.cookie == 42)
    #expect(plainRecord.wakeSource == false)
    #expect(destination.canAcceptMigration(plainRecord, from: source) == true)
  }
}

@Test func fullDestinationRefusesMigrationNondestructively() throws {
  try withQueuePair(destinationCount: 1) { source, destination in
    guard destination.arm(deadline: 50, at: at(0), tolerance: .strict, cookie: 51) != nil
    else { Issue.record("destination arm refused"); return }
    guard source.arm(deadline: 100, at: at(0), tolerance: .strict, cookie: 52) != nil
    else { Issue.record("arm refused"); return }
    guard let record = source.peekEarliestForMigration() else { Issue.record("peek empty"); return }
    #expect(destination.canAcceptMigration(record, from: source) == false)
    #expect(destination.armMigrated(record, from: source) == nil)
    #expect(source.count == 1)
    #expect(destination.count == 1)
  }
}

@Test func migrationRecordValidationRejectsMalformedCopies() throws {
  try withQueuePair { source, _ in
    guard let key = source.arm(deadline: 100, at: at(0), tolerance: .strict, cookie: 61)
    else { Issue.record("arm refused"); return }
    // A zero cookie can never name a kernel object, and a window end before
    // its deadline would invert the coalescing contract.
    #expect(TimerMigration(
      key: key, cookie: 0, deadline: 100, windowEnd: 100, period: 0, wakeSource: false) == nil)
    #expect(TimerMigration(
      key: key, cookie: 61, deadline: 100, windowEnd: 99, period: 0, wakeSource: false) == nil)
    #expect(TimerMigration(
      key: key, cookie: 61, deadline: 100, windowEnd: 100, period: 0, wakeSource: false) != nil)
  }
}
