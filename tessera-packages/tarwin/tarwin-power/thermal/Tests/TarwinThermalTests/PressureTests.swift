import TarwinPower
import TarwinSched
import TarwinThermal
import XCTest

final class ThermalPressureTests: XCTestCase {
  private let limits = ClusterThermalLimits(
    nominalHz: 3_000, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
    windowNs: 1_000, utilityBackgroundNs: 250, userInitiatedNs: 500)!

  private func evaluation(_ band: ThermalBand, complete: Bool = true) -> ThermalZoneEvaluation {
    ThermalZoneEvaluation(
      band: band, zoneCount: 1, skinZoneCount: 0, staleCount: complete ? 0 : 1,
      complete: complete)
  }

  func testVisibleStateFailsClosedAndLevelsMatchTheLibTesseraNumbering() {
    XCTAssertEqual(thermalLevelNumber(.nominal), 0)
    XCTAssertEqual(thermalLevelNumber(.fair), 1)
    XCTAssertEqual(thermalLevelNumber(.serious), 2)
    XCTAssertEqual(thermalLevelNumber(.critical), 3)
    XCTAssertEqual(thermalVisibleBand(evaluation(.nominal)), .nominal)
    XCTAssertEqual(thermalVisibleBand(evaluation(.fair, complete: false)), .critical)
  }

  func testAcceptedFrequencyStepsPropagateOnlyTheBandsOwnClassCaps() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    var programmed: [UInt64] = []
    let decision = ThermalClusterPressure.propagate(
      evaluation: evaluation(.serious), governor: &governor, limits: limits
    ) { frequency in
      programmed.append(frequency)
      return true
    }
    XCTAssertEqual(programmed, [1_600])
    XCTAssertEqual(decision.measuredBand, .serious)
    XCTAssertEqual(decision.enforcedBand, .serious)
    XCTAssertFalse(decision.escalated)
    XCTAssertTrue(decision.actuatorAccepted)
    XCTAssertTrue(decision.frequencyEnforced)
    XCTAssertFalse(decision.thermalHeadroom)
    XCTAssertEqual(decision.ceilingHz, 1_600)
    XCTAssertEqual(decision.throttle.windowNS, 1_000)
    XCTAssertEqual(decision.throttle.backgroundCapPpb, 250_000_000)
    XCTAssertEqual(decision.throttle.utilityCapPpb, 250_000_000)
    XCTAssertNil(decision.throttle.initiatedCapPpb)
    XCTAssertNil(decision.throttle.capPpb(for: SchedClass.interactive))
    XCTAssertNil(decision.throttle.capPpb(for: SchedClass.deadline))
  }

  func testFairIsFrequencyOnlyAndNominalIsTheOnlyPlacementHeadroom() {
    for band in [ThermalBand.fair, .nominal] {
      var governor = ClusterGovernor(limits: limits, now: 0)
      let decision = ThermalClusterPressure.propagate(
        evaluation: evaluation(band), governor: &governor, limits: limits
      ) { _ in true }
      XCTAssertEqual(decision.measuredBand, band)
      XCTAssertEqual(decision.enforcedBand, band)
      XCTAssertNil(decision.throttle.backgroundCapPpb)
      XCTAssertNil(decision.throttle.utilityCapPpb)
      XCTAssertNil(decision.throttle.initiatedCapPpb)
      XCTAssertEqual(decision.thermalHeadroom, band == .nominal)
    }
  }

  func testCriticalAddsTheUserInitiatedAndDefaultCap() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    let decision = ThermalClusterPressure.propagate(
      evaluation: evaluation(.critical), governor: &governor, limits: limits
    ) { _ in true }
    XCTAssertEqual(decision.enforcedBand, .critical)
    XCTAssertEqual(decision.throttle.capPpb(for: SchedClass.background), 250_000_000)
    XCTAssertEqual(decision.throttle.capPpb(for: SchedClass.utility), 250_000_000)
    XCTAssertEqual(decision.throttle.capPpb(for: SchedClass.initiated), 500_000_000)
    XCTAssertEqual(decision.throttle.capPpb(for: SchedClass.normal), 500_000_000)
    XCTAssertNil(decision.throttle.capPpb(for: SchedClass.interactive))
    XCTAssertNil(decision.throttle.capPpb(for: SchedClass.deadline))
  }

  func testUnkeptFrequencyCeilingTakesTheNextEnforcementStep() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    let application = ThermalClusterPressure.program(
      evaluation: evaluation(.fair), governor: &governor
    ) { frequency in
      frequency == 2_400
    }
    XCTAssertTrue(application.actuatorAccepted)
    let decision = ThermalClusterPressure.decision(
      for: application, limits: limits, ceilingKept: false)
    XCTAssertEqual(decision.measuredBand, .fair)
    XCTAssertEqual(decision.enforcedBand, .serious)
    XCTAssertTrue(decision.escalated)
    XCTAssertFalse(decision.frequencyEnforced)
    XCTAssertFalse(decision.thermalHeadroom)
    XCTAssertEqual(decision.throttle.backgroundCapPpb, 250_000_000)
    XCTAssertEqual(decision.throttle.utilityCapPpb, 250_000_000)
    XCTAssertNil(decision.throttle.initiatedCapPpb)
  }

  func testUnkeptSeriousCeilingEscalatesToCriticalAndNominalHasNoFurtherStep() {
    for (band, expected) in [(ThermalBand.serious, ThermalBand.critical), (.nominal, .nominal)] {
      var governor = ClusterGovernor(limits: limits, now: 0)
      let application = ThermalClusterPressure.program(
        evaluation: evaluation(band), governor: &governor
      ) { _ in true }
      let decision = ThermalClusterPressure.decision(
        for: application, limits: limits, ceilingKept: false)
      XCTAssertEqual(decision.enforcedBand, expected)
      XCTAssertEqual(decision.escalated, expected != band)
      XCTAssertFalse(decision.frequencyEnforced)
      XCTAssertFalse(decision.thermalHeadroom)
    }
  }

  func testActuatorRefusalIsNotEvidenceOfEnforcement() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    let application = ThermalClusterPressure.program(
      evaluation: evaluation(.fair), governor: &governor
    ) { _ in false }
    XCTAssertFalse(application.actuatorAccepted)
    XCTAssertEqual(application.ceilingHz, 0)
    let decision = ThermalClusterPressure.decision(
      for: application, limits: limits, ceilingKept: true)
    XCTAssertFalse(decision.actuatorAccepted)
    XCTAssertFalse(decision.frequencyEnforced)
    XCTAssertEqual(decision.enforcedBand, .serious)
  }

  func testIncompleteInputIsCriticalBeforePropagation() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    var programmed: [UInt64] = []
    let decision = ThermalClusterPressure.propagate(
      evaluation: evaluation(.nominal, complete: false), governor: &governor, limits: limits
    ) {
      programmed.append($0)
      return true
    }
    XCTAssertEqual(programmed, [800])
    XCTAssertEqual(decision.measuredBand, .critical)
    XCTAssertFalse(decision.inputComplete)
    XCTAssertFalse(decision.thermalHeadroom)
    XCTAssertEqual(decision.enforcedBand, .critical)
  }
}
