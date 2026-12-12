import ACPIPowerDevices
import EmbeddedController
import XCTest

/// Smart Battery sample scaling and state translation into the `Battery`
/// family reading.
final class SmartBatteryReadingTests: XCTestCase {
  private func identity(
    mode: UInt16 = 0, specificationInfo: UInt16 = 0x0031,
    fullChargeCapacity: UInt16 = 4_200, designCapacity: UInt16 = 4_800,
    designVoltage: UInt16 = 11_100
  ) -> SmartBatteryIdentitySample {
    SmartBatteryIdentitySample(
      remainingCapacityAlarm: 400, remainingTimeAlarm: 20,
      mode: SmartBatteryMode(rawValue: mode), fullChargeCapacity: fullChargeCapacity,
      cycleCount: 91, designCapacity: designCapacity, designVoltage: designVoltage,
      specification: SmartBatterySpecificationInfo(rawValue: specificationInfo),
      manufactureDate: SmartBatteryManufactureDate(rawValue: 0x4aad), serialNumber: 0x1234,
      manufacturerName: Array("maker".utf8), deviceName: Array("pack".utf8),
      deviceChemistry: Array("LION".utf8))
  }

  private func state(
    voltage: UInt16 = 11_100, current: Int16, remainingCapacity: UInt16,
    relativeStateOfCharge: UInt16, status: UInt16
  ) -> SmartBatteryStateSample {
    SmartBatteryStateSample(
      temperatureDeciKelvin: 2_990, voltage: voltage, current: current,
      averageCurrent: current, remainingCapacity: remainingCapacity,
      relativeStateOfCharge: relativeStateOfCharge,
      status: SmartBatteryStatus(rawValue: status))
  }

  func testSmartChargerACPresenceIsTheChargerOnlineReading() {
    XCTAssertEqual(
      ChargerReading(smartBatteryChargerStatus: SmartBatteryChargerStatus(rawValue: 0x8010)),
      ChargerReading(online: true))
    XCTAssertEqual(
      ChargerReading(smartBatteryChargerStatus: SmartBatteryChargerStatus(rawValue: 0x0010)),
      ChargerReading(online: false))
  }

  func testChargeModeDischargingScalesCapacitiesFlowAndTime() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        current: -1_000, remainingCapacity: 2_100, relativeStateOfCharge: 50,
        status: 0x00c0))

    XCTAssertTrue(reading.present)
    XCTAssertEqual(reading.state, .discharging)
    XCTAssertFalse(reading.critical)
    XCTAssertFalse(reading.chargeLimiting)
    XCTAssertEqual(reading.percent, 50)
    XCTAssertEqual(reading.remainingMilliwattHours, 23_310)
    XCTAssertEqual(reading.fullMilliwattHours, 46_620)
    XCTAssertEqual(reading.designMilliwattHours, 53_280)
    XCTAssertEqual(reading.milliwatts, 11_100)
    XCTAssertEqual(reading.millivolts, 11_100)
    XCTAssertEqual(reading.milliamperes, 1_000)
    XCTAssertEqual(reading.healthPercent, 88)
    XCTAssertEqual(reading.cycleCount, 91)
    XCTAssertEqual(reading.secondsToEmpty, 7_560)
    XCTAssertNil(reading.secondsToFull)
  }

  func testPowerModeChargingUsesNativeEnergyCapacityForTimeToFull() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(
        mode: 0x8000, fullChargeCapacity: 5_000, designCapacity: 5_200),
      state: state(
        voltage: 12_000, current: 2_000, remainingCapacity: 2_500,
        relativeStateOfCharge: 48, status: 0x0080))

    XCTAssertEqual(reading.state, .charging)
    XCTAssertEqual(reading.percent, 48)
    XCTAssertEqual(reading.remainingMilliwattHours, 25_000)
    XCTAssertEqual(reading.fullMilliwattHours, 50_000)
    XCTAssertEqual(reading.designMilliwattHours, 52_000)
    XCTAssertEqual(reading.milliwatts, 24_000)
    XCTAssertEqual(reading.milliamperes, 2_000)
    XCTAssertEqual(reading.healthPercent, 96)
    XCTAssertNil(reading.secondsToEmpty)
    XCTAssertEqual(reading.secondsToFull, 3_750)
  }

  func testTranslatedReadingsComposeIntoPowerSupplySummary() {
    let battery = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        current: -1_000, remainingCapacity: 2_100, relativeStateOfCharge: 50,
        status: 0x00c0))
    let charger = ChargerReading(
      smartBatteryChargerStatus: SmartBatteryChargerStatus(rawValue: 0x0010))

    let summary = PowerSupplySummary(batteries: [battery], chargers: [charger])

    XCTAssertEqual(summary.batteryPercent, 50)
    XCTAssertEqual(summary.state, .discharging)
    XCTAssertEqual(summary.externalPower, false)
    XCTAssertEqual(summary.secondsToEmpty, 7_560)
    XCTAssertEqual(summary.drawMilliwatts, 11_100)
  }

  func testDecimalScaleAppliesToCapacityAndCurrentTogether() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(specificationInfo: 0x1031),
      state: state(
        current: -100, remainingCapacity: 210, relativeStateOfCharge: 50,
        status: 0x00c0))

    // The current/capacity scale nibble multiplies both sides of the time
    // ratio and the capacity used for energy, so these are the same exact
    // values as the unscaled fixture whose raw words are ten times larger.
    XCTAssertEqual(reading.remainingMilliwattHours, 23_310)
    XCTAssertEqual(reading.milliamperes, 1_000)
    XCTAssertEqual(reading.milliwatts, 11_100)
    XCTAssertEqual(reading.secondsToEmpty, 7_560)
  }

  func testScalingThatCannotFitMakesOnlyScaledMeasurementsUnknown() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(
        specificationInfo: 0xf031, fullChargeCapacity: .max, designCapacity: .max),
      state: state(
        current: Int16.min, remainingCapacity: .max, relativeStateOfCharge: 50,
        status: 0x00c0))

    XCTAssertEqual(reading.percent, 50)
    XCTAssertNil(reading.remainingMilliwattHours)
    XCTAssertNil(reading.fullMilliwattHours)
    XCTAssertNil(reading.designMilliwattHours)
    XCTAssertNil(reading.milliamperes)
    XCTAssertNil(reading.milliwatts)
    // The current/capacity scale cancels out of the mAh/mA ratio, so the
    // time remains exact even when either scaled measurement field does not.
    XCTAssertEqual(reading.secondsToEmpty, 7_199)
    // Both capacity words are UInt16.max, so their ratio remains exact even
    // though neither scaled capacity fits the family's energy fields.
    XCTAssertEqual(reading.healthPercent, 100)
    XCTAssertEqual(reading.state, .discharging)
  }

  func testZeroDesignCapacityMakesHealthUnknown() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(designCapacity: 0),
      state: state(
        current: -1_000, remainingCapacity: 2_100, relativeStateOfCharge: 50,
        status: 0x00c0))

    XCTAssertNil(reading.healthPercent)
    XCTAssertEqual(reading.percent, 50)
  }

  func testFullyChargedHasPrecedenceOverChargeDirectionEvidence() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        current: 0, remainingCapacity: 4_200, relativeStateOfCharge: 100, status: 0x00a0))

    XCTAssertEqual(reading.state, .full)
    XCTAssertNil(reading.secondsToEmpty)
    XCTAssertNil(reading.secondsToFull)
  }

  func testTerminateDischargeIsTheCriticalBatteryEvidence() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        current: -500, remainingCapacity: 100, relativeStateOfCharge: 2, status: 0x08c0))

    XCTAssertEqual(reading.state, .discharging)
    XCTAssertTrue(reading.critical)
  }

  func testOutOfRangeRelativeChargeIsUnknownRatherThanClamped() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        current: -500, remainingCapacity: 100, relativeStateOfCharge: 101, status: 0x00c0))

    XCTAssertNil(reading.percent)
    XCTAssertEqual(reading.remainingMilliwattHours, 1_110)
  }

  func testPowerModeTimeUsesTheExactVoltageRatioBeforeRounding() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(
        mode: 0x8000, fullChargeCapacity: 2, designCapacity: 2),
      state: state(
        voltage: 999, current: 1, remainingCapacity: 1,
        relativeStateOfCharge: 50, status: 0x0080))

    // One milliampere at 999 millivolts floors to zero milliwatts for the
    // family power field, but the remaining ten-milliwatt-hour count still
    // has an exact nonzero time-to-full ratio of 10 / 0.999 hours.
    XCTAssertEqual(reading.milliwatts, 0)
    XCTAssertEqual(reading.secondsToFull, 36_036)
  }

  func testZeroPresentVoltageKeepsCurrentButMakesPowerUnknown() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(),
      state: state(
        voltage: 0, current: 1_000, remainingCapacity: 2_100,
        relativeStateOfCharge: 50, status: 0x0080))

    XCTAssertEqual(reading.millivolts, 0)
    XCTAssertEqual(reading.milliamperes, 1_000)
    XCTAssertNil(reading.milliwatts)
    // Charge-mode time is a native mAh/mA ratio and does not depend on the
    // voltage used only for the family's power field.
    XCTAssertEqual(reading.secondsToFull, 7_560)
  }

  func testPowerModeTimeWithAWideDenominatorFloorsToZero() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(
        mode: 0x8000, specificationInfo: 0xff31,
        fullChargeCapacity: .max, designCapacity: .max),
      state: state(
        voltage: .max, current: .max, remainingCapacity: 0,
        relativeStateOfCharge: 0, status: 0x0080))

    XCTAssertNil(reading.milliamperes)
    XCTAssertNil(reading.milliwatts)
    // The exact capacity/power ratio is far below one second. Widening the
    // voltage denominator must produce that integer floor rather than
    // overflowing or reporting the ratio as unavailable.
    XCTAssertEqual(reading.secondsToFull, 0)
  }

  func testPowerModeWithoutPresentVoltageCannotEstimateTime() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(mode: 0x8000),
      state: state(
        voltage: 0, current: 1_000, remainingCapacity: 2_100,
        relativeStateOfCharge: 50, status: 0x0080))

    XCTAssertEqual(reading.milliamperes, 1_000)
    XCTAssertNil(reading.milliwatts)
    XCTAssertNil(reading.secondsToFull)
  }

  func testChargeCapacityWithoutDesignVoltageCannotBecomeEnergy() {
    let reading = BatteryReading(
      smartBatteryIdentity: identity(designVoltage: 0),
      state: state(
        current: -1_000, remainingCapacity: 2_100, relativeStateOfCharge: 50,
        status: 0x00c0))

    XCTAssertEqual(reading.percent, 50)
    XCTAssertNil(reading.remainingMilliwattHours)
    XCTAssertNil(reading.fullMilliwattHours)
    XCTAssertNil(reading.designMilliwattHours)
    XCTAssertEqual(reading.milliamperes, 1_000)
    XCTAssertEqual(reading.secondsToEmpty, 7_560)
  }
}
