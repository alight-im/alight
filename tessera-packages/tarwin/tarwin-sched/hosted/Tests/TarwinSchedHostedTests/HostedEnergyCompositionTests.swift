import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedHosted
import XCTest

/// Boot composition of hosted process-energy accounting from the same
/// operating-point evidence the scheduler already uses for frequency and
/// placement.
final class HostedEnergyCompositionTests: XCTestCase {
  private func installIdleStates(on machine: HostedMachine) -> Bool {
    guard let state = HostedIdleState(
      entryLatency: 1, wakeLatency: 2, minResidency: 2,
      localTimerStops: false, losesContext: false)
    else { return false }
    return machine.installIdleStates([.architectural, state], cpus: 0..<machine.cpuCount)
  }

  private var latencyPolicy: IdleLatencyPolicy {
    IdleLatencyPolicy(
      background: .max, utility: 1_000, normal: 500, initiated: 250,
      interactive: 100, deadline: 0)
  }

  private func clusteredTables() -> HostedKernelSchedulerTables? {
    guard let machine = HostedMachine(cpuCount: 2, counter: .manual(start: 0))
    else { return nil }
    guard let slow = HostedOperatingPoint(hz: 600, capacity: 100, powerMicrowatts: 300),
      let fast = HostedOperatingPoint(hz: 1_200, capacity: 200, powerMicrowatts: 600),
      machine.installClusters([
        HostedClusterDescription(cpus: 0..<2, points: [slow, fast], transitionLatency: 40)
      ]),
      installIdleStates(on: machine),
      let boost = FrequencyBoostPolicy(
        background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
        deadline: 0)
    else { return nil }
    return HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost,
      idlePower: [[20, 5], [20, 5]], idleLatencyPolicy: latencyPolicy)
  }

  /// The composition must not carry a second hand-written energy table. Its
  /// published model is the accounting form of the pinned scheduler tables:
  /// one shared hosted cluster input becomes one exact compact table per CPU.
  func testCompositionDerivesExactAccountingModelFromSchedulerTables() throws {
    let tables = try XCTUnwrap(clusteredTables())
    XCTAssertEqual(tables.energyAccountingPointCount, 4)

    let composition = try XCTUnwrap(HostedKernelEnergyComposition.pin(
      id: 7, accountCapacity: 2, counterCapacity: 1, tables: tables))
    XCTAssertEqual(composition.accountCapacity, 2)
    XCTAssertEqual(composition.counterCapacity, 1)
    XCTAssertEqual(composition.cpuCount, 2)
    XCTAssertEqual(composition.pointCount, 4)
    XCTAssertEqual(composition.model.powerMicrowatts(cpu: 0, frequencyHz: 600), 300)
    XCTAssertEqual(composition.model.powerMicrowatts(cpu: 0, frequencyHz: 1_200), 600)
    XCTAssertEqual(composition.model.powerMicrowatts(cpu: 1, frequencyHz: 600), 300)
    XCTAssertEqual(composition.model.powerMicrowatts(cpu: 1, frequencyHz: 1_200), 600)
    XCTAssertNil(composition.model.powerMicrowatts(cpu: 0, frequencyHz: 900))
    XCTAssertNotNil(composition.energyRunBook(on: 0))
    XCTAssertNotNil(composition.energyRunBook(on: 1))
    XCTAssertNil(composition.energyRunBook(on: 2))
  }

  /// Owner storage is pinned inside the composition and keeps the run book's
  /// generationed account protocol exact: opening dirties the fresh book and
  /// closing yields the settled zero-time usage of a process that never ran.
  func testPinnedOwnerOpensAndClosesGenerationedProcessAccounts() throws {
    let tables = try XCTUnwrap(clusteredTables())
    let composition = try XCTUnwrap(HostedKernelEnergyComposition.pin(
      id: 9, accountCapacity: 2, counterCapacity: 0, tables: tables))
    XCTAssertTrue(composition.runBook.isFresh)

    let account = try XCTUnwrap(composition.withAccountOwner { $0.openProcess(at: 1) })
    XCTAssertEqual(account.book, 9)
    XCTAssertEqual(account.slot, 1)
    XCTAssertFalse(composition.runBook.isFresh)
    XCTAssertEqual(composition.withAccountOwner { $0.activeAccountCount }, 1)

    let final = try XCTUnwrap(composition.withAccountOwner { $0.close(account) })
    XCTAssertEqual(final.runtimeNs, 0)
    XCTAssertEqual(final.unmodelledNs, 0)
    XCTAssertEqual(final.microjoules, 0)
    XCTAssertEqual(composition.withAccountOwner { $0.activeAccountCount }, 0)
  }

  /// A hosted machine without frequency clusters has no certified power
  /// operating points. Composition still pins exact runtime/unmodelled-time
  /// accounting rather than manufacturing zero-power energy evidence.
  func testHomogeneousMachineComposesExplicitlyUnmodelledEnergyEvidence() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
      deadline: 0))
    guard installIdleStates(on: machine) else {
      return XCTFail("the fixed homogeneous idle states install")
    }
    let tables = try XCTUnwrap(HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost,
      idlePower: [[20, 5], [20, 5]], idleLatencyPolicy: latencyPolicy))
    XCTAssertEqual(tables.energyAccountingPointCount, 0)

    let composition = try XCTUnwrap(HostedKernelEnergyComposition.pin(
      id: 11, accountCapacity: 1, counterCapacity: 0, tables: tables))
    XCTAssertEqual(composition.pointCount, 0)
    XCTAssertNil(composition.model.powerMicrowatts(cpu: 0, frequencyHz: 600))
    XCTAssertNil(composition.model.powerMicrowatts(cpu: 1, frequencyHz: 600))
  }

  /// Counter storage pinned by the composition participates in the same
  /// owner epoch as process accounts. Cumulative driver evidence is charged
  /// only after its baseline and is settled exactly before account close.
  func testPinnedOwnerSettlesComposedDriverCounterStorage() throws {
    let tables = try XCTUnwrap(clusteredTables())
    let composition = try XCTUnwrap(HostedKernelEnergyComposition.pin(
      id: 13, accountCapacity: 1, counterCapacity: 1, tables: tables))
    let account = try XCTUnwrap(composition.withAccountOwner { $0.openProcess(at: 0) })
    let counter = try XCTUnwrap(composition.withAccountOwner {
      $0.bindCounter(at: 0, for: account, source: .gpu, baseline: 40)
    })

    XCTAssertTrue(composition.withAccountOwner {
      $0.report(counter, sequence: 1, cumulativeMicrojoules: 55)
    })
    XCTAssertTrue(composition.withAccountOwner {
      $0.finish(counter, sequence: 2, cumulativeMicrojoules: 70)
    })
    let final = try XCTUnwrap(composition.withAccountOwner { $0.close(account) })
    XCTAssertEqual(final.cpuMicrojoules, 0)
    XCTAssertEqual(final.gpuMicrojoules, 30)
    XCTAssertEqual(final.microjoules, 30)
  }

  /// Malformed fixed geometry is refused before any owner or run-book storage
  /// can be published as a live accounting epoch.
  func testMalformedCompositionGeometryIsRefused() throws {
    let tables = try XCTUnwrap(clusteredTables())
    XCTAssertNil(HostedKernelEnergyComposition.pin(
      id: 0, accountCapacity: 1, counterCapacity: 0, tables: tables))
    XCTAssertNil(HostedKernelEnergyComposition.pin(
      id: 1, accountCapacity: 0, counterCapacity: 0, tables: tables))
    XCTAssertNil(HostedKernelEnergyComposition.pin(
      id: 1, accountCapacity: 1, counterCapacity: -1, tables: tables))
  }
}
