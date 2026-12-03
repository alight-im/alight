import TarwinPower
import TarwinPowerLog
import TarwinTrace
import XCTest

/// A kernel log in test storage and the logger service reading its ring.
private final class Log {
  let storage: UnsafeMutableRawBufferPointer
  let log: KernelLog
  let view: KernelLogRingView
  var drain: KernelLogDrain
  var clock: UInt64 = 0
  var clockReads = 0

  init(capacity: UInt64 = 64, filter: KernelLogFilter = KernelLogFilter(defaultLevel: .trace)) {
    storage = .allocate(
      byteCount: Int(KernelLog.storageBytes(capacity: capacity)!), alignment: 4096)
    log = KernelLog(storage: storage, capacity: capacity, filter: filter)!
    view = KernelLogRingView(mapping: log.ringRegion)!
    drain = KernelLogDrain(capacity: view.capacity)!
  }
  deinit { storage.deallocate() }

  func tick() -> UInt64 {
    clock += 1
    clockReads += 1
    return clock
  }

  @discardableResult
  func report(_ event: PowerLogEvent, cpu: UInt64 = 0) -> KernelLogWriteResult {
    log.report(event, cpu: cpu, at: tick)
  }

  func report(_ evaluation: ThermalZoneEvaluation, since state: inout ThermalLogState)
    -> KernelLogWriteResult?
  {
    log.report(evaluation, since: &state, cpu: 0, at: tick)
  }

  /// Every entry the logger service takes from the ring now.
  func take() -> [Taken] {
    var entries = [Taken]()
    while true {
      let result = drain.step(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: { entry in
          entries.append(
            Taken(
              category: entry.category, level: entry.level, time: entry.monotonicNanos,
              truncated: entry.truncated,
              text: String(
                decoding: (0..<Int(entry.length)).map { entry.bytes[$0] }, as: UTF8.self)))
          return true
        },
        releaseTail: { view.releaseTail($0) })
      if result != .progress { return entries }
    }
  }
}

private struct Taken {
  let category: KernelCategory
  let level: KernelLogLevel
  let time: UInt64
  let truncated: Bool
  let text: String
}

private func filter(_ rules: [KernelLogListEntry]) -> KernelLogFilter {
  let subsystem = Array("tessera.kernel".utf8)
  return KernelLogFilter(
    subsystemByteCount: UInt64(subsystem.count), subsystemByte: { subsystem[Int($0)] },
    entryCount: UInt64(rules.count), entry: { rules[Int($0)] })!
}

private let levels: [KernelLogLevel] = [.trace, .debug, .info, .notice, .warning, .error, .fault]

/// A log list recording `categories` at `minimum` and above, nothing else.
private func recording(_ categories: [KernelCategory], from minimum: KernelLogLevel)
  -> KernelLogFilter
{
  var rules = [KernelLogListEntry]()
  for category in categories {
    for level in levels where level.rawValue >= minimum.rawValue {
      rules.append(KernelLogListEntry(category: category, level: level, action: .enable))
    }
  }
  return filter(rules)
}

private func evaluation(_ band: ThermalBand, zones: Int = 3, stale: Int = 0)
  -> ThermalZoneEvaluation
{
  ThermalZoneEvaluation(
    band: band, zoneCount: zones, skinZoneCount: 0, staleCount: stale, complete: stale == 0)
}

/// Every kind of event, with its numbers at the given value.
private func everyEvent(_ number: UInt64) -> [PowerLogEvent] {
  var events: [PowerLogEvent] = [
    .recovering,
    .shutdown(.accepted(.powerOff)), .shutdown(.accepted(.restart)),
    .shutdown(.deviceRefused), .shutdown(.platformRefused),
    .deviceUnanswered(device: number, suspending: true),
    .deviceUnanswered(device: number, suspending: false),
    .actuatorRefused(cluster: number),
    .frequencyCeiling(cluster: number, hertz: number),
  ]
  let states: [SystemPowerState] = [.running, .suspendToIdle, .connectedStandby, .off]
  let causes: [PowerStateCause] = [
    .request, .wakeInterrupt, .wakeTimer, .wakeNetworkPattern, .policyChange, .refused,
    .spurious, .maintenanceDone,
  ]
  for from in states {
    for to in states {
      for phase in [StandbyPhase.none, .idle, .maintenance] {
        for cause in causes {
          events.append(
            .state(PowerStateEvent(boot: number, from: from, to: to, phase: phase, cause: cause)))
        }
      }
    }
  }
  for mode in [SleepMode.suspendToIdle, .connectedStandby] {
    for refusal in [SleepRefusal.blocked, .busy, .unsupported] {
      events.append(.sleepRefused(mode, refusal))
    }
  }
  for kind in [WakeLockKind.cpu, .display, .audio, .network] {
    for end in [WakeLockEnd.expired, .revoked] {
      events.append(.wakeLock(end, process: number, kind: kind))
    }
  }
  let bands: [ThermalBand] = [.nominal, .fair, .serious, .critical]
  for previous in [nil] + bands.map(Optional.some) {
    for now in bands {
      events.append(
        .thermal(previous: previous, now: now, zones: number, stale: 0, complete: true))
      events.append(
        .thermal(previous: previous, now: now, zones: number, stale: number, complete: false))
    }
  }
  return events
}

final class TarwinPowerLogTests: XCTestCase {
  func testEachEventReachesTheLoggerUnderItsCategoryLevelAndTime() {
    let box = Log(capacity: 1024)
    let events = everyEvent(7)
    for event in events {
      XCTAssertEqual(box.report(event, cpu: 3), .stored)
    }
    let taken = box.take()
    XCTAssertEqual(taken.count, events.count)
    for (index, event) in events.enumerated() where index < taken.count {
      XCTAssertEqual(taken[index].category, event.category)
      XCTAssertEqual(taken[index].level, event.level)
      XCTAssertEqual(taken[index].time, UInt64(index + 1))
      XCTAssertFalse(taken[index].truncated)
      XCTAssertFalse(taken[index].text.isEmpty)
    }
    XCTAssertEqual(box.view.lost, 0)
  }

  func testPowerAndThermalEventsAreSeparateCategories() {
    let power = Log(capacity: 1024, filter: recording([.power], from: .trace))
    let thermal = Log(capacity: 1024, filter: recording([.thermal], from: .trace))
    for event in everyEvent(1) {
      let asPower = power.report(event)
      let asThermal = thermal.report(event)
      // Exactly one of the two lists records any event.
      XCTAssertNotEqual(asPower == .stored, asThermal == .stored)
      XCTAssertEqual(asPower == .stored, event.category == .power)
      XCTAssertEqual(asThermal == .stored, event.category == .thermal)
    }
    XCTAssertTrue(power.take().allSatisfy { $0.category == .power })
    XCTAssertTrue(thermal.take().allSatisfy { $0.category == .thermal })
  }

  func testADisabledEventReadsNoClockAndTakesNoSlot() {
    let box = Log(filter: KernelLogFilter(defaultLevel: nil))
    for event in everyEvent(9) {
      XCTAssertEqual(box.report(event), .filtered)
    }
    XCTAssertEqual(box.clockReads, 0)
    XCTAssertEqual(box.view.head(), 0)
    XCTAssertEqual(box.view.lost, 0)
  }

  func testTheStateMachinesOwnChangesAreLoggedAsTheyHappen() throws {
    let box = Log()
    var machine = SystemPowerStateMachine(
      bootNow: 0, standby: StandbyPolicy(maintenanceBudget: 100, spuriousLimit: 2)!)
    var changes = [PowerStateEvent]()
    changes.append(try XCTUnwrap(machine.beginSleep(.suspendToIdle, at: 1)))
    changes.append(try XCTUnwrap(machine.finishSleep(.wake(.timer), at: 2)).event)
    changes.append(try XCTUnwrap(machine.beginSleep(.suspendToIdle, at: 3)))
    changes.append(try XCTUnwrap(machine.finishSleep(.deviceRefused, at: 4)).event)
    changes.append(try XCTUnwrap(machine.powerOff(at: 5)))
    for change in changes {
      XCTAssertEqual(box.report(.state(change)), .stored)
    }
    let taken = box.take()
    XCTAssertEqual(taken.count, changes.count)
    // The wake and the refusal leave the same state for the same state, and
    // a reader of the log can still tell them apart; the same change reads
    // the same each time.
    XCTAssertNotEqual(taken[1].text, taken[3].text)
    XCTAssertEqual(taken[0].text, taken[2].text)
    XCTAssertEqual(Set(taken.map(\.text)).count, Set(changes.map(\.traceValue)).count)
  }

  func testAListForProblemsKeepsFailuresAndDropsRoutineChanges() {
    let box = Log(filter: recording([.power, .thermal], from: .warning))
    let routine: [PowerLogEvent] = [
      .state(
        PowerStateEvent(
          boot: 1, from: .running, to: .suspendToIdle, phase: .none, cause: .request)),
      .state(
        PowerStateEvent(
          boot: 2, from: .suspendToIdle, to: .running, phase: .none, cause: .wakeTimer)),
      .sleepRefused(.suspendToIdle, .blocked),
      .wakeLock(.expired, process: 4, kind: .cpu),
      .shutdown(.accepted(.restart)),
      .thermal(previous: nil, now: .nominal, zones: 2, stale: 0, complete: true),
      .frequencyCeiling(cluster: 0, hertz: 1_800_000_000),
    ]
    let problems: [PowerLogEvent] = [
      .state(
        PowerStateEvent(
          boot: 3, from: .suspendToIdle, to: .running, phase: .none, cause: .refused)),
      .recovering,
      .shutdown(.deviceRefused),
      .deviceUnanswered(device: 12, suspending: true),
      .thermal(previous: .fair, now: .serious, zones: 2, stale: 0, complete: true),
      .thermal(previous: .serious, now: .critical, zones: 2, stale: 0, complete: true),
      .thermal(previous: .nominal, now: .critical, zones: 2, stale: 1, complete: false),
      .actuatorRefused(cluster: 1),
    ]
    for event in routine { XCTAssertEqual(box.report(event), .filtered) }
    for event in problems { XCTAssertEqual(box.report(event), .stored) }
    XCTAssertEqual(box.take().count, problems.count)
  }

  func testAThermalStateIsNeverLoggedBelowACoolerOne() {
    let bands: [ThermalBand] = [.nominal, .fair, .serious, .critical]
    var last: UInt8 = 0
    for band in bands {
      let level = PowerLogEvent.thermal(
        previous: nil, now: band, zones: 1, stale: 0, complete: true
      ).level.rawValue
      XCTAssertGreaterThanOrEqual(level, last)
      last = level
    }
    // Input that cannot be trusted is at least as loud as the hottest state.
    for band in bands {
      XCTAssertGreaterThanOrEqual(
        PowerLogEvent.thermal(previous: nil, now: band, zones: 1, stale: 1, complete: false)
          .level.rawValue, last)
    }
  }

  func testTheThermalPollLogsChangesOnly() {
    let box = Log()
    var state = ThermalLogState()
    // First evaluation after boot is reported whatever it is.
    XCTAssertEqual(box.report(evaluation(.nominal), since: &state), .stored)
    for _ in 0..<50 {
      XCTAssertNil(box.report(evaluation(.nominal), since: &state))
    }
    XCTAssertEqual(box.report(evaluation(.serious), since: &state), .stored)
    XCTAssertNil(box.report(evaluation(.serious), since: &state))
    // A zone going stale holds Critical: reported once, and once more when
    // every zone is fresh again even though the state stays Critical.
    XCTAssertEqual(box.report(evaluation(.nominal, stale: 1), since: &state), .stored)
    XCTAssertNil(box.report(evaluation(.fair, stale: 2), since: &state))
    XCTAssertEqual(box.report(evaluation(.critical), since: &state), .stored)
    XCTAssertEqual(box.report(evaluation(.nominal), since: &state), .stored)

    let taken = box.take()
    XCTAssertEqual(taken.count, 5)
    XCTAssertTrue(taken.allSatisfy { $0.category == .thermal })
    XCTAssertEqual(Set(taken.map(\.text)).count, 5)
  }

  func testTheRegistrysEvaluationsDriveTheThermalLog() {
    var slots = [ThermalZoneSlot](repeating: ThermalZoneSlot(), count: 2)
    var buckets = [Int](repeating: -1, count: 2)
    let box = Log()
    slots.withUnsafeMutableBufferPointer { slots in
      buckets.withUnsafeMutableBufferPointer { buckets in
        var zones = ThermalZones(slots: slots, ownerBuckets: buckets)!
        var state = ThermalLogState()
        let zone = zones.register(
          owner: 7, origin: .firmwareTable, role: .platform,
          fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: 100)
        XCTAssertNotEqual(zone, 0)
        // No sample yet: in force as Critical with incomplete input.
        XCTAssertEqual(
          box.report(zones.evaluate(now: 1, handheld: false), since: &state), .stored)
        XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 40_000, now: 10))
        XCTAssertEqual(
          box.report(zones.evaluate(now: 11, handheld: false), since: &state), .stored)
        XCTAssertNil(box.report(zones.evaluate(now: 20, handheld: false), since: &state))
        XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 70_000, now: 30))
        XCTAssertEqual(
          box.report(zones.evaluate(now: 31, handheld: false), since: &state), .stored)
        // The sample ages out.
        XCTAssertEqual(
          box.report(zones.evaluate(now: 500, handheld: false), since: &state), .stored)
        XCTAssertNil(box.report(zones.evaluate(now: 600, handheld: false), since: &state))
      }
    }
    let taken = box.take()
    XCTAssertEqual(taken.count, 4)
    // Missing and stale input are the loudest entries.
    let quietest = taken.map(\.level.rawValue).min()!
    XCTAssertEqual(taken[1].level.rawValue, quietest)
    XCTAssertGreaterThan(taken[0].level.rawValue, taken[2].level.rawValue)
    XCTAssertEqual(taken[3].level, taken[0].level)
  }

  func testAdmissionAnswersAndLockStatesMapToWhatIsLogged() {
    XCTAssertNil(SleepRefusal(.admitted(4)))
    XCTAssertEqual(SleepRefusal(.blocked), .blocked)
    XCTAssertEqual(SleepRefusal(.busy), .busy)
    XCTAssertEqual(SleepRefusal(.unsupported), .unsupported)
    XCTAssertNil(WakeLockEnd(.active))
    XCTAssertEqual(WakeLockEnd(.expired), .expired)
    XCTAssertEqual(WakeLockEnd(.revoked), .revoked)
  }

  func testEveryEntryFitsWithItsNumbersAtTheirLargestAndCarriesThem() {
    let box = Log(capacity: 1024)
    let events = everyEvent(.max)
    for event in events {
      let message = PowerLogMessage(event)
      XCTAssertFalse(message.overflowed)
      XCTAssertLessThanOrEqual(UInt64(message.count), KernelLogWireLayout.payloadBytes)
      XCTAssertEqual(box.report(event), .stored)
    }
    XCTAssertTrue(box.take().allSatisfy { !$0.truncated })

    // The subject of an entry is readable in it.
    for number in [0, 1, 9, 10, 4096, 1_234_567_890_123, UInt64.max] {
      box.report(.wakeLock(.revoked, process: number, kind: .display))
      box.report(.deviceUnanswered(device: number, suspending: false))
      box.report(.actuatorRefused(cluster: number))
      box.report(.frequencyCeiling(cluster: 2, hertz: number))
      for entry in box.take() {
        let words = entry.text.split(separator: " ")
        XCTAssertTrue(words.contains(Substring(String(number))), entry.text)
      }
    }
    // Different events never read the same.
    let texts = events.map { event -> String in
      let message = PowerLogMessage(event)
      return String(
        decoding: (0..<message.count).map { message.byte(UInt64($0)) }, as: UTF8.self)
    }
    XCTAssertEqual(Set(texts).count, events.count)
  }

  func testAFullLogCountsTheEntryAsLostAndTheCallerGoesOn() {
    let box = Log(capacity: 64)
    for device in 0..<64 {
      XCTAssertEqual(
        box.report(.deviceUnanswered(device: UInt64(device), suspending: true)), .stored)
    }
    XCTAssertEqual(box.report(.recovering), .full)
    XCTAssertEqual(box.view.lost, 1)
    XCTAssertEqual(box.take().count, 64)
    XCTAssertEqual(box.report(.recovering), .stored)
  }

  func testLoggingCostDoesNotGrowWithTheLogAndADisabledEntryIsCheap() {
    let event = PowerLogEvent.thermal(
      previous: .fair, now: .serious, zones: 12, stale: 0, complete: true)
    let clock = ContinuousClock()
    func nanoseconds(_ duration: Duration) -> Double {
      let parts = duration.components
      return Double(parts.seconds) * 1e9 + Double(parts.attoseconds) / 1e9
    }
    /// Nanoseconds per report on a log of `capacity` records that the
    /// logger service keeps drained.
    func stored(capacity: UInt64) -> Double {
      let box = Log(capacity: capacity)
      let rounds = 200
      var best = Double.infinity
      for _ in 0..<5 {
        let start = clock.now
        for _ in 0..<rounds {
          for _ in 0..<64 { box.report(event) }
          box.view.releaseTail(box.view.head())
        }
        best = min(best, nanoseconds(clock.now - start) / Double(rounds * 64))
      }
      XCTAssertEqual(box.view.lost, 0)
      return best
    }
    func disabled() -> Double {
      let box = Log(filter: KernelLogFilter(defaultLevel: nil))
      let rounds = 200_000
      var best = Double.infinity
      for _ in 0..<5 {
        let start = clock.now
        for _ in 0..<rounds { box.report(event) }
        best = min(best, nanoseconds(clock.now - start) / Double(rounds))
      }
      XCTAssertEqual(box.clockReads, 0)
      return best
    }
    let small = stored(capacity: 64)
    let large = stored(capacity: 65_536)
    let off = disabled()
    print(
      "power log: \(Int(small)) ns per entry on a 64-record log, \(Int(large)) ns on 65,536, "
        + "\(Int(off)) ns disabled")
    // Same work whatever the log holds; generous for a shared machine.
    XCTAssertLessThan(large, small * 4 + 2_000)
    XCTAssertLessThan(off, small)
  }
}
