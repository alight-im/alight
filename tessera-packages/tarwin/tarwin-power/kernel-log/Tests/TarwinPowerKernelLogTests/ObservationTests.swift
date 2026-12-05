import TarwinPower
import TarwinPowerKernelLog
import TarwinPowerLog
import TarwinTrace
import XCTest

private final class Log {
  let storage: UnsafeMutableRawBufferPointer
  let log: KernelLog
  let view: KernelLogRingView
  var drain: KernelLogDrain
  var clock: UInt64 = 0

  init(capacity: UInt64 = 128) {
    storage = .allocate(
      byteCount: Int(KernelLog.storageBytes(capacity: capacity)!), alignment: 4096)
    log = KernelLog(
      storage: storage, capacity: capacity,
      filter: KernelLogFilter(defaultLevel: .trace))!
    view = KernelLogRingView(mapping: log.ringRegion)!
    drain = KernelLogDrain(capacity: view.capacity)!
  }

  deinit { storage.deallocate() }

  func tick() -> UInt64 {
    clock += 1
    return clock
  }

  func take() -> [Taken] {
    var entries = [Taken]()
    while true {
      let result = drain.step(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: { entry in
          entries.append(
            Taken(
              category: entry.category, level: entry.level, time: entry.monotonicNanos,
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
  let text: String
}

private func evaluation(
  _ band: ThermalBand, zones: Int = 2, stale: Int = 0
) -> ThermalZoneEvaluation {
  ThermalZoneEvaluation(
    band: band, zoneCount: zones, skinZoneCount: 0, staleCount: stale,
    complete: stale == 0)
}

final class TarwinPowerKernelLogTests: XCTestCase {
  func testSleepObservationLogsTheSameTransitionItReturnsForTracing() throws {
    let box = Log()
    let standby = try XCTUnwrap(StandbyPolicy(maintenanceBudget: 100, spuriousLimit: 2))
    var observation = PowerTransitionObservation(bootNow: 0, standby: standby)

    let admitted = observation.reportSleepAdmitted(
      .connectedStandby, token: 9, at: 10, log: box.log, cpu: 2, clock: { box.tick() })
    let finished = observation.reportSleepFinished(
      .wake(.timer), at: 20, log: box.log, cpu: 2, clock: { box.tick() })

    XCTAssertEqual(admitted?.to, .connectedStandby)
    XCTAssertEqual(finished?.followUp, .maintain(until: 120))
    XCTAssertEqual(observation.state, .connectedStandby)
    XCTAssertEqual(observation.phase, .maintenance)

    let entries = box.take()
    XCTAssertEqual(entries.count, 2)
    XCTAssertTrue(entries.allSatisfy { $0.category == .power && !$0.text.isEmpty })
    XCTAssertEqual(entries.map(\.time), [1, 2])
  }

  func testAcceptedShutdownLogsBothTerminalStateAndShutdownAudit() {
    let box = Log()
    var observation = PowerTransitionObservation(bootNow: 0)

    let event = observation.reportShutdownAccepted(
      .restart, at: 5, log: box.log, cpu: 1, clock: { box.tick() })

    XCTAssertEqual(event?.to, .off)
    XCTAssertEqual(observation.state, .off)
    let entries = box.take()
    XCTAssertEqual(entries.count, 2)
    XCTAssertTrue(entries.allSatisfy { $0.category == .power })
    XCTAssertNotEqual(entries[0].text, entries[1].text)
  }

  func testCallOutcomesWithoutATransitionHookAreLoggedWithoutChangingState() {
    let box = Log()
    let observation = PowerTransitionObservation(bootNow: 0)

    XCTAssertEqual(
      box.log.reportSleepTransition(
        .blocked, mode: .suspendToIdle, cpu: 0, at: { box.tick() }), .stored)
    XCTAssertEqual(
      box.log.reportSleepTransition(
        .unsupported, mode: .connectedStandby, cpu: 0, at: { box.tick() }), .stored)
    XCTAssertEqual(
      box.log.reportShutdownResult(
        .finished(.platformRefused), cpu: 0, at: { box.tick() }), .stored)
    XCTAssertEqual(
      box.log.reportShutdownResult(.busy, cpu: 0, at: { box.tick() }), nil)
    XCTAssertEqual(
      box.log.reportShutdownResult(
        .finished(.accepted(.powerOff)), cpu: 0, at: { box.tick() }), nil)

    XCTAssertEqual(observation.state, .running)
    let entries = box.take()
    XCTAssertEqual(entries.count, 3)
    XCTAssertTrue(entries.allSatisfy { $0.category == .power })
  }

  func testThermalObservationLogsOnlyChangesInTheStateInForce() {
    let box = Log()
    var observation = PowerThermalObservation()

    XCTAssertEqual(
      observation.reportEvaluation(
        evaluation(.nominal), log: box.log, cpu: 3, clock: { box.tick() }), .stored)
    for _ in 0..<20 {
      XCTAssertNil(
        observation.reportEvaluation(
          evaluation(.nominal), log: box.log, cpu: 3, clock: { box.tick() }))
    }
    XCTAssertEqual(
      observation.reportEvaluation(
        evaluation(.serious), log: box.log, cpu: 3, clock: { box.tick() }), .stored)
    XCTAssertNil(
      observation.reportEvaluation(
        evaluation(.serious, stale: 0), log: box.log, cpu: 3, clock: { box.tick() }))
    XCTAssertEqual(
      observation.reportEvaluation(
        evaluation(.fair, stale: 1), log: box.log, cpu: 3, clock: { box.tick() }), .stored)

    let entries = box.take()
    XCTAssertEqual(entries.count, 3)
    XCTAssertTrue(entries.allSatisfy { $0.category == .thermal })
  }

  func testTerminalWakeLockEndsAreLoggedAndActiveOnesAreNot() {
    let box = Log()
    let holder = WakeHolder(process: 44, id: 9, scope: .system, kind: .network)

    XCTAssertNil(box.log.reportWakeLockEnd(holder, state: .active, cpu: 0, at: { box.tick() }))
    XCTAssertEqual(
      box.log.reportWakeLockEnd(holder, state: .expired, cpu: 0, at: { box.tick() }), .stored)
    XCTAssertEqual(
      box.log.reportWakeLockEnd(holder, state: .revoked, cpu: 0, at: { box.tick() }), .stored)

    let entries = box.take()
    XCTAssertEqual(entries.count, 2)
    XCTAssertTrue(entries.allSatisfy { $0.category == .power })
    XCTAssertNotEqual(entries[0].text, entries[1].text)
  }

  func testFrequencyProgrammingOutcomeIsLoggedOnlyWhenHardwareIsTouched() {
    let box = Log()

    XCTAssertEqual(
      box.log.reportFrequencyCeiling(
        .applied, cluster: 2, hertz: 1_500_000_000, cpu: 0, at: { box.tick() }), .stored)
    XCTAssertEqual(
      box.log.reportFrequencyCeiling(
        .actuatorRefused, cluster: 2, hertz: 1_500_000_000, cpu: 0, at: { box.tick() }),
      .stored)
    XCTAssertNil(
      box.log.reportFrequencyCeiling(
        .unsatisfiable, cluster: 2, hertz: 1, cpu: 0, at: { box.tick() }))
    XCTAssertNil(
      box.log.reportFrequencyCeiling(
        .noSuchCluster, cluster: 9, hertz: 1, cpu: 0, at: { box.tick() }))

    let entries = box.take()
    XCTAssertEqual(entries.count, 2)
    XCTAssertTrue(entries.allSatisfy { $0.category == .thermal })
    XCTAssertNotEqual(entries[0].level, entries[1].level)
  }
}
