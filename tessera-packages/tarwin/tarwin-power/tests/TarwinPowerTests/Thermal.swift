import TarwinPower
import TarwinSched
import XCTest

final class ThermalTests: XCTestCase {
  let limits = ClusterThermalLimits(
    nominalHz: 3000, fairHz: 2500, seriousHz: 1800, criticalHz: 1000, windowNs: 100,
    utilityBackgroundNs: 20, userInitiatedNs: 45)!
  func z(_ t: Int) -> ThermalZone {
    ThermalZone(millidegrees: t, fair: 50, serious: 65, critical: 80)
  }
  func testHardwareCapPrecedesBudgetAndSkinAppliesWhileDocked() {
    var g = ClusterGovernor(limits: limits, now: 0)
    XCTAssertEqual(g.reserve(.deadline, now: 0, wanted: 4), 0)
    XCTAssertTrue(g.refresh(zones: [z(50)], skin: z(0), handheld: true, fresh: true) { $0 == 2500 })
    XCTAssertEqual(g.reserve(.background, now: 3, wanted: 12), 12)
    XCTAssertTrue(
      g.refresh(zones: [z(20)], skin: z(65), handheld: true, fresh: true) { $0 == 1800 })
    XCTAssertEqual(g.reserve(.utility, now: 5, wanted: 88), 8)
    XCTAssertEqual(g.reserve(.background, now: 5, wanted: 88), 0)
    XCTAssertTrue(
      g.refresh(zones: [z(20)], skin: z(90), handheld: true, fresh: true) { $0 == 1000 })
    XCTAssertEqual(g.reserve(.initiated, now: 5, wanted: 80), 45)
    XCTAssertEqual(g.reserve(.standard, now: 6, wanted: 80), 80)
    XCTAssertEqual(g.reserve(.interactive, now: 6, wanted: 1000), 94)
    XCTAssertEqual(g.reserve(.deadline, now: 2, wanted: 100), 0)
    XCTAssertEqual(g.reserve(.background, now: 105, wanted: 100), 20)
    XCTAssertEqual(g.reserve(.initiated, now: 299, wanted: 100), 1)
  }
  func testUncappedUseBeforeEscalationExhaustsLaterClassCaps() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    XCTAssertTrue(governor.refresh(zones: [z(20)], skin: nil, handheld: false, fresh: true) { $0 == 3000 })
    XCTAssertEqual(governor.reserve(.background, now: 0, wanted: 30), 30)
    XCTAssertEqual(governor.reserve(.initiated, now: 0, wanted: 60), 60)

    XCTAssertTrue(governor.refresh(zones: [z(66)], skin: nil, handheld: false, fresh: true) { $0 == 1800 })
    // The 30 CPU-ns already granted to low-priority work exceeds the 20 CPU-ns
    // Serious allowance. Escalation leaves no allowance; it must not trap or
    // treat the unsigned excess as a fresh budget.
    XCTAssertEqual(governor.reserve(.utility, now: 1, wanted: 1), 0)
    // UserInitiated is still uncapped in Serious and continues to accrue usage.
    XCTAssertEqual(governor.reserve(.initiated, now: 1, wanted: 5), 5)

    XCTAssertTrue(governor.refresh(zones: [z(90)], skin: nil, handheld: false, fresh: true) { $0 == 1000 })
    XCTAssertEqual(governor.reserve(.initiated, now: 2, wanted: 1), 0)
    XCTAssertEqual(governor.reserve(.interactive, now: 2, wanted: 1), 1)
  }

  func testFixedStorageThermalZoneDecision() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    let zones = [z(20), z(66)]
    zones.withUnsafeBufferPointer { buffer in
      XCTAssertEqual(thermalBand(buffer), .serious)
      XCTAssertTrue(
        governor.refresh(zones: buffer, skin: nil, handheld: false, fresh: true) { $0 == 1800 })
    }
    XCTAssertEqual(governor.band, .serious)
    XCTAssertEqual(governor.maximumHz, 1800)
  }

  func testMissingOrStaleMeasurementsAndActuatorFailure() {
    var g = ClusterGovernor(limits: limits, now: 0)
    XCTAssertFalse(g.refresh(zones: [z(0)], skin: nil, handheld: true, fresh: true) { _ in false })
    XCTAssertEqual(g.maximumHz, 0)
    XCTAssertEqual(g.reserve(.interactive, now: 0, wanted: 1), 0)
    XCTAssertTrue(g.refresh(zones: [z(0)], skin: nil, handheld: false, fresh: false) { $0 == 1000 })
    XCTAssertTrue(g.refresh(zones: [z(0)], skin: z(90), handheld: false, fresh: true) { $0 == 3000 })
    XCTAssertTrue(g.refresh(zones: [z(0)], skin: z(90), handheld: true, fresh: true) { $0 == 1000 })
    XCTAssertEqual(g.reserve(.deadline, now: .max - 2, wanted: 99), 2)
    XCTAssertEqual(g.reserve(.deadline, now: .max, wanted: 1), 0)
  }

  func testSchedulerClassMappingIsExplicitAndUnknownIsNotProtected() {
    XCTAssertEqual(thermalWork(for: SchedClass.background), .background)
    XCTAssertEqual(thermalWork(for: SchedClass.utility), .utility)
    XCTAssertEqual(thermalWork(for: SchedClass.normal), .standard)
    XCTAssertEqual(thermalWork(for: SchedClass.initiated), .initiated)
    XCTAssertEqual(thermalWork(for: SchedClass.interactive), .interactive)
    XCTAssertEqual(thermalWork(for: SchedClass.deadline), .deadline)
    XCTAssertNil(thermalWork(for: 255))
  }

  func testIncompleteComposedEvaluationCannotSelectACoolerBand() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    let inconsistent = ThermalZoneEvaluation(
      band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: false)
    XCTAssertTrue(
      governor.refresh(evaluation: inconsistent) { frequency in
        frequency == 1000
      })
    XCTAssertEqual(governor.band, .critical)
    XCTAssertEqual(governor.maximumHz, 1000)
  }

  func testFirmwareCeilingIsIndependentMandatoryAndFailClosed() {
    var governor = ClusterGovernor(limits: limits, now: 0)
    var programmed: [UInt64] = []
    XCTAssertTrue(
      governor.refresh(zones: [z(20)], skin: nil, handheld: false, fresh: true) {
        programmed.append($0)
        return $0 == 3000
      })
    XCTAssertEqual(governor.maximumHz, 3000)

    // Service policy and firmware are separate ceilings: the lower one wins,
    // and clearing one never clears the other.
    XCTAssertTrue(governor.setPolicyCeiling(2_200) { programmed.append($0); return $0 == 2_200 })
    XCTAssertTrue(governor.setFirmwareCeiling(1_500) { programmed.append($0); return $0 == 1_500 })
    XCTAssertEqual(governor.maximumHz, 1_500)
    XCTAssertEqual(governor.policyCeilingHz, 2_200)
    XCTAssertEqual(governor.firmwareCeilingHz, 1_500)
    XCTAssertTrue(governor.setPolicyCeiling(0) { programmed.append($0); return $0 == 1_500 })
    XCTAssertEqual(governor.maximumHz, 1_500)
    XCTAssertTrue(governor.setFirmwareCeiling(0) { programmed.append($0); return $0 == 3000 })
    XCTAssertEqual(governor.maximumHz, 3000)
    XCTAssertEqual(programmed, [3000, 2_200, 1_500, 1_500, 3000])

    // A firmware ceiling whose write fails is retained as mandatory input;
    // the governor denies new slices rather than running above it.
    XCTAssertFalse(governor.setFirmwareCeiling(1_000) { _ in false })
    XCTAssertEqual(governor.firmwareCeilingHz, 1_000)
    XCTAssertEqual(governor.maximumHz, 0)
    XCTAssertEqual(governor.reserve(.interactive, now: 1, wanted: 1), 0)
    XCTAssertTrue(governor.setFirmwareCeiling(1_000) { $0 == 1_000 })
    XCTAssertEqual(governor.maximumHz, 1_000)
    XCTAssertEqual(governor.reserve(.interactive, now: 1, wanted: 1), 1)

    // Losing dynamic firmware input is not clearing it and is not evidence
    // that the old number still holds. The next valid read is the only way
    // back onto the machine.
    var invalidRequest: UInt64?
    XCTAssertFalse(governor.invalidateFirmwareCeiling { invalidRequest = $0; return false })
    XCTAssertEqual(invalidRequest, 0)
    XCTAssertFalse(governor.firmwareCeilingValid)
    XCTAssertEqual(governor.firmwareCeilingHz, 1_000)
    XCTAssertEqual(governor.maximumHz, 0)
    XCTAssertEqual(governor.reserve(.interactive, now: 2, wanted: 1), 0)
    XCTAssertTrue(governor.setFirmwareCeiling(1_500) { $0 == 1_500 })
    XCTAssertTrue(governor.firmwareCeilingValid)
    XCTAssertEqual(governor.maximumHz, 1_500)
    XCTAssertEqual(governor.reserve(.interactive, now: 2, wanted: 1), 1)
  }

  func testSchedulerPolicyEscalatesInSpecOrderAndProtectsInteractiveWork() {
    for band in [ThermalBand.nominal, .fair] {
      let policy = thermalThrottlePolicy(for: band, limits: limits)
      XCTAssertTrue(policy.isValid)
      for qos in [
        SchedClass.background, SchedClass.utility, SchedClass.normal, SchedClass.initiated,
        SchedClass.interactive, SchedClass.deadline,
      ] {
        XCTAssertNil(policy.capPpb(for: qos))
      }
    }
    let serious = thermalThrottlePolicy(for: .serious, limits: limits)
    XCTAssertEqual(serious.windowNS, 100)
    XCTAssertEqual(serious.capPpb(for: SchedClass.background), 200_000_000)
    XCTAssertEqual(serious.capPpb(for: SchedClass.utility), 200_000_000)
    XCTAssertNil(serious.capPpb(for: SchedClass.normal))
    XCTAssertNil(serious.capPpb(for: SchedClass.initiated))
    XCTAssertNil(serious.capPpb(for: SchedClass.interactive))
    XCTAssertNil(serious.capPpb(for: SchedClass.deadline))

    let critical = thermalThrottlePolicy(for: .critical, limits: limits)
    XCTAssertEqual(critical.capPpb(for: SchedClass.background), 200_000_000)
    XCTAssertEqual(critical.capPpb(for: SchedClass.utility), 200_000_000)
    XCTAssertEqual(critical.capPpb(for: SchedClass.initiated), 450_000_000)
    // TS-148: Default shares the UserInitiated cap, so unclassified work
    // cannot escape the step by staying unclassified.
    XCTAssertEqual(critical.capPpb(for: SchedClass.normal), 450_000_000)
    XCTAssertNil(critical.capPpb(for: SchedClass.interactive))
    XCTAssertNil(critical.capPpb(for: SchedClass.deadline))
  }
}
