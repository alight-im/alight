import TarwinPower
import TarwinSched
import TarwinThermal
import XCTest

func withThermalPropagationTable<Result>(
  _ capacity: Int, _ body: (inout ThermalPropagationTable) throws -> Result
) rethrows -> Result {
  var slots = [ThermalPropagationSlot](repeating: ThermalPropagationSlot(), count: capacity)
  return try slots.withUnsafeMutableBufferPointer { storage in
    var table = ThermalPropagationTable(slots: storage)!
    return try body(&table)
  }
}

final class ThermalPropagationTests: XCTestCase {
  private let limits = ClusterThermalLimits(
    nominalHz: 3_000, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
    windowNs: 1_000, utilityBackgroundNs: 250, userInitiatedNs: 500)!

  private func evaluation(_ band: ThermalBand, complete: Bool = true) -> ThermalZoneEvaluation {
    ThermalZoneEvaluation(
      band: band, zoneCount: 1, skinZoneCount: 0, staleCount: complete ? 0 : 1,
      complete: complete)
  }

  private func application(
    _ band: ThermalBand, complete: Bool = true, ceiling: UInt64 = 2_400,
    accepted: Bool = true
  ) -> ThermalFrequencyApplication {
    ThermalFrequencyApplication(
      measuredBand: band, inputComplete: complete, ceilingHz: accepted ? ceiling : 0,
      actuatorAccepted: accepted, cpuThrottlePercent: accepted ? 20 : 100)
  }

  func testRegistrationIsDirectConstantTimeAndRemovalClearsDecisions() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertFalse(table.register(cluster: 1, limits: limits))
      XCTAssertFalse(table.register(cluster: 2, limits: limits))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.target(cluster: 1)?.cluster, 1)
      XCTAssertNil(table.target(cluster: 2))
      var order: [UInt32] = []
      table.forEachTarget { order.append($0.cluster) }
      XCTAssertEqual(order, [1, 0])

      XCTAssertFalse(table.remove(cluster: 2))
      XCTAssertTrue(table.remove(cluster: 1))
      XCTAssertNil(table.target(cluster: 1))
      XCTAssertEqual(table.count, 1)
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      order.removeAll()
      table.forEachTarget { order.append($0.cluster) }
      XCTAssertEqual(order, [0, 1])
    }
  }

  func testFrequencyPhaseCompletesEveryClusterBeforeClassEnforcementBegins() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      var events: [String] = []
      let round = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { cluster, _ in
          events.append("frequency\(cluster)")
          return application(.fair)
        },
        frequencyKept: { cluster, _ in
          events.append("kept\(cluster)")
          return true
        },
        enforce: { cluster, _ in
          events.append("enforce\(cluster)")
        })
      XCTAssertEqual(round.targets, 2)
      XCTAssertEqual(round.programmed, 2)
      XCTAssertEqual(round.frequencyEnforced, 2)
      XCTAssertEqual(events, [
        "frequency1", "frequency0", "kept1", "enforce1", "kept0", "enforce0",
      ])
    }
  }

  func testFrequencyEvidenceIsPropagatedClusterByCluster() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      var decisions: [UInt32: ThermalPressureDecision] = [:]
      let round = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { _, _ in application(.fair) },
        frequencyKept: { cluster, _ in cluster == 0 },
        enforce: { cluster, decision in decisions[cluster] = decision })
      XCTAssertEqual(round.visibleBand, .fair)
      XCTAssertEqual(round.frequencyEnforced, 1)
      XCTAssertEqual(round.escalated, 1)
      XCTAssertEqual(decisions[0]?.measuredBand, .fair)
      XCTAssertEqual(decisions[0]?.enforcedBand, .fair)
      XCTAssertNil(decisions[0]?.throttle.backgroundCapPpb)
      XCTAssertEqual(decisions[1]?.measuredBand, .fair)
      XCTAssertEqual(decisions[1]?.enforcedBand, .serious)
      XCTAssertTrue(decisions[1]?.escalated ?? false)
      XCTAssertEqual(decisions[1]?.throttle.backgroundCapPpb, 250_000_000)
      XCTAssertEqual(decisions[1]?.throttle.utilityCapPpb, 250_000_000)
      XCTAssertNil(decisions[1]?.throttle.initiatedCapPpb)
      XCTAssertEqual(table.decision(cluster: 0), decisions[0])
      XCTAssertEqual(table.decision(cluster: 1), decisions[1])
      XCTAssertFalse(table.thermalHeadroom(cluster: 0))
      XCTAssertFalse(table.thermalHeadroom(cluster: 1))
    }
  }

  func testMissingFrequencyApplicationFailsClosedRatherThanLeavingClusterUnrestricted() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      var decisions: [UInt32: ThermalPressureDecision] = [:]
      let round = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { cluster, _ in
          cluster == 0 ? application(.fair) : nil
        },
        frequencyKept: { _, application in application.actuatorAccepted },
        enforce: { cluster, decision in decisions[cluster] = decision })
      XCTAssertEqual(round.programmed, 1)
      XCTAssertEqual(round.missingPrograms, 1)
      XCTAssertEqual(round.actuatorRefusals, 1)
      XCTAssertEqual(decisions[1]?.ceilingHz, 0)
      XCTAssertFalse(decisions[1]?.frequencyEnforced ?? true)
      XCTAssertEqual(decisions[1]?.enforcedBand, .serious)
      XCTAssertEqual(decisions[1]?.cpuThrottlePercent, 100)
    }
  }

  func testIncompleteInputIsTheCriticalVisibleStateForEveryCluster() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      var bands: [ThermalBand] = []
      let round = table.propagate(
        evaluation: evaluation(.nominal, complete: false),
        programFrequency: { _, evaluation in
          application(thermalVisibleBand(evaluation), complete: evaluation.complete, ceiling: 800)
        },
        frequencyKept: { _, _ in true },
        enforce: { _, decision in bands.append(decision.measuredBand) })
      XCTAssertEqual(round.visibleBand, .critical)
      XCTAssertFalse(round.inputComplete)
      XCTAssertEqual(bands, [.critical, .critical])
      XCTAssertEqual(table.decision(cluster: 0)?.enforcedBand, .critical)
      XCTAssertEqual(table.decision(cluster: 0)?.throttle.capPpb(for: SchedClass.initiated), 500_000_000)
      XCTAssertNil(table.decision(cluster: 0)?.throttle.capPpb(for: SchedClass.interactive))
      XCTAssertNil(table.decision(cluster: 0)?.throttle.capPpb(for: SchedClass.deadline))
    }
  }

  func testPropagationUsesTheRealClusterGovernors() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      var governor0 = ClusterGovernor(limits: limits, now: 0)
      var governor1 = ClusterGovernor(limits: limits, now: 0)
      var programmed: [UInt32: UInt64] = [:]
      let round = table.propagate(
        evaluation: evaluation(.serious),
        programFrequency: { cluster, evaluation in
          if cluster == 0 {
            return ThermalClusterPressure.program(
              evaluation: evaluation, governor: &governor0
            ) { frequency in
              programmed[0] = frequency
              return true
            }
          }
          return ThermalClusterPressure.program(
            evaluation: evaluation, governor: &governor1
          ) { frequency in
            programmed[1] = frequency
            return true
          }
        },
        frequencyKept: { _, application in application.actuatorAccepted },
        enforce: { _, _ in })
      XCTAssertEqual(programmed, [0: 1_600, 1: 1_600])
      XCTAssertEqual(round.frequencyEnforced, 2)
      XCTAssertEqual(table.decision(cluster: 0)?.ceilingHz, 1_600)
      XCTAssertEqual(table.decision(cluster: 1)?.throttle.backgroundCapPpb, 250_000_000)
    }
  }

  func testRemovalBetweenRoundsDropsTheClusterFromTheRoundAndLookup() {
    withThermalPropagationTable(2) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertTrue(table.register(cluster: 1, limits: limits))
      _ = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { _, _ in application(.fair) },
        frequencyKept: { _, _ in true },
        enforce: { _, _ in })
      XCTAssertNotNil(table.decision(cluster: 1))
      XCTAssertTrue(table.remove(cluster: 1))
      var enforced: [UInt32] = []
      let round = table.propagate(
        evaluation: evaluation(.serious),
        programFrequency: { _, _ in application(.serious, ceiling: 1_600) },
        frequencyKept: { _, _ in true },
        enforce: { cluster, _ in enforced.append(cluster) })
      XCTAssertEqual(round.targets, 1)
      XCTAssertEqual(enforced, [0])
      XCTAssertNil(table.decision(cluster: 1))
      XCTAssertFalse(table.thermalHeadroom(cluster: 1))
    }
  }

  func testLaterFrequencyEvidenceLiftsEscalationWithoutChangingVisibleBand() {
    withThermalPropagationTable(1) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      var enforced: [ThermalPressureDecision] = []
      _ = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { _, _ in application(.fair) },
        frequencyKept: { _, _ in false },
        enforce: { _, decision in enforced.append(decision) })
      XCTAssertEqual(enforced.last?.enforcedBand, .serious)
      XCTAssertFalse(enforced.last?.frequencyEnforced ?? true)
      enforced.removeAll()

      var refresh = table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, decision in
        enforced.append(decision)
      }
      XCTAssertEqual(refresh?.changed, true)
      XCTAssertEqual(enforced.count, 1)
      XCTAssertEqual(refresh?.decision.measuredBand, .fair)
      XCTAssertEqual(refresh?.decision.enforcedBand, .fair)
      XCTAssertTrue(refresh?.decision.frequencyEnforced ?? false)
      XCTAssertFalse(refresh?.decision.escalated ?? true)
      XCTAssertEqual(table.decision(cluster: 0), refresh?.decision)

      enforced.removeAll()
      refresh = table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, decision in
        enforced.append(decision)
      }
      XCTAssertEqual(refresh?.changed, false)
      XCTAssertEqual(enforced.count, 0)

      refresh = table.refreshFrequencyEvidence(cluster: 0, ceilingKept: false) { _, decision in
        enforced.append(decision)
      }
      XCTAssertEqual(refresh?.changed, true)
      XCTAssertEqual(enforced.count, 1)
      XCTAssertEqual(refresh?.decision.measuredBand, .fair)
      XCTAssertEqual(refresh?.decision.enforcedBand, .serious)
    }
  }

  func testNominalFrequencyEvidenceArrivalRestoresPlacementHeadroom() {
    withThermalPropagationTable(1) { table in
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      _ = table.propagate(
        evaluation: evaluation(.nominal),
        programFrequency: { _, _ in application(.nominal, ceiling: 3_000) },
        frequencyKept: { _, _ in false },
        enforce: { _, _ in })
      XCTAssertEqual(table.decision(cluster: 0)?.enforcedBand, .nominal)
      XCTAssertFalse(table.decision(cluster: 0)?.frequencyEnforced ?? true)
      XCTAssertFalse(table.thermalHeadroom(cluster: 0))

      var enforced: [ThermalPressureDecision] = []
      let refresh = table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, decision in
        enforced.append(decision)
      }
      XCTAssertEqual(refresh?.changed, true)
      XCTAssertEqual(enforced.count, 1)
      XCTAssertEqual(refresh?.decision.enforcedBand, .nominal)
      XCTAssertTrue(refresh?.decision.frequencyEnforced ?? false)
      XCTAssertTrue(refresh?.decision.thermalHeadroom ?? false)
      XCTAssertTrue(table.thermalHeadroom(cluster: 0))
    }
  }

  func testFrequencyEvidenceRefreshRefusesUnknownRemovedOrNeverPropagatedClusters() {
    withThermalPropagationTable(1) { table in
      XCTAssertNil(table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, _ in })
      XCTAssertNil(table.refreshFrequencyEvidence(cluster: 1, ceilingKept: true) { _, _ in })
      XCTAssertTrue(table.register(cluster: 0, limits: limits))
      XCTAssertNil(table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, _ in })
      _ = table.propagate(
        evaluation: evaluation(.fair),
        programFrequency: { _, _ in application(.fair) },
        frequencyKept: { _, _ in true },
        enforce: { _, _ in })
      XCTAssertTrue(table.remove(cluster: 0))
      XCTAssertNil(table.refreshFrequencyEvidence(cluster: 0, ceilingKept: true) { _, _ in })
    }
  }
}
