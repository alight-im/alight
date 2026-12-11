import TarwinPower
import TarwinSchedEnergy
import TarwinSchedHosted
import XCTest

final class ThermalPressureTests: XCTestCase {
  func testHostedThermalLimitsConvertToTheExactSchedulerLadder() throws {
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_200, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
      windowNs: 10_000_000, utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))
    let ladder = try XCTUnwrap(thermalResponseLadder(limits: limits))

    XCTAssertEqual(ladder.nominal.frequencyCeilingPpb, 1_000_000_000)
    XCTAssertEqual(ladder.fair.frequencyCeilingPpb, 750_000_000)
    XCTAssertEqual(ladder.serious.frequencyCeilingPpb, 500_000_000)
    XCTAssertEqual(ladder.critical.frequencyCeilingPpb, 250_000_000)
    XCTAssertNil(ladder.fair.backgroundCapPpb)
    XCTAssertEqual(ladder.serious.backgroundCapPpb, 100_000_000)
    XCTAssertEqual(ladder.serious.utilityCapPpb, 100_000_000)
    XCTAssertEqual(ladder.critical.initiatedCapPpb, 500_000_000)
  }

  func testThermalBandsMapToPressureLevelsInOrder() {
    XCTAssertEqual(thermalPressureLevel(for: .nominal), .nominal)
    XCTAssertEqual(thermalPressureLevel(for: .fair), .fair)
    XCTAssertEqual(thermalPressureLevel(for: .serious), .serious)
    XCTAssertEqual(thermalPressureLevel(for: .critical), .critical)

    let completeNominal = ThermalZoneEvaluation(
      band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)
    let incompleteNominal = ThermalZoneEvaluation(
      band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 1, complete: false)
    XCTAssertEqual(thermalPressureLevel(for: completeNominal), .nominal)
    XCTAssertEqual(thermalPressureLevel(for: incompleteNominal), .critical)
  }

  func testNonMonotonicRuntimeAllowancesDoNotFormAPartialLadder() throws {
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_200, fairHz: 2_400, seriousHz: 1_600, criticalHz: 800,
      windowNs: 10_000_000, utilityBackgroundNs: 6_000_000, userInitiatedNs: 5_000_000))
    XCTAssertNil(thermalResponseLadder(limits: limits))
  }

  func testFrequencySharesRoundDownRatherThanAdmittingExtraFrequency() throws {
    // 2/3 is exact enough to expose rounding: floor is 666666666, while any
    // upward rounding would be 666666667 and would admit more than the
    // certified fraction.
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 3_000, fairHz: 2_000, seriousHz: 1_000, criticalHz: 500,
      windowNs: 1_000, utilityBackgroundNs: 100, userInitiatedNs: 500))
    let ladder = try XCTUnwrap(thermalResponseLadder(limits: limits))
    XCTAssertEqual(ladder.fair.frequencyCeilingPpb, 666_666_666)
  }
}
