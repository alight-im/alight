import XCTest

@testable import TarwinPower

func withThermalZones<Result>(
  _ capacity: Int, _ body: (inout ThermalZones) throws -> Result
) rethrows -> Result {
  var slots = [ThermalZoneSlot](repeating: ThermalZoneSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { buffer in
    try ownerBuckets.withUnsafeMutableBufferPointer { ownerBuffer in
      var zones = ThermalZones(slots: buffer, ownerBuckets: ownerBuffer)!
      return try body(&zones)
    }
  }
}

final class ThermalZoneRegistryTests: XCTestCase {
  func testRegistrationValidationGenerationsAndOwnerAuthority() {
    withThermalZones(2) { zones in
      XCTAssertEqual(
        zones.register(
          owner: 0, origin: .firmwareTable, role: .platform,
          fair: 50, serious: 65, critical: 80, staleAfter: 100), 0)
      XCTAssertEqual(
        zones.register(
          owner: 1, origin: .firmwareTable, role: .platform,
          fair: 50, serious: 65, critical: 80, staleAfter: 0), 0)
      XCTAssertEqual(
        zones.register(
          owner: 1, origin: .firmwareTable, role: .platform,
          fair: 65, serious: 65, critical: 80, staleAfter: 100), 0)
      let first = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50, serious: 65, critical: 80, staleAfter: 100)
      XCTAssertNotEqual(first, 0)
      XCTAssertTrue(zones.record(owner: 7, id: first, millidegrees: 66_000, now: 10))
      XCTAssertFalse(zones.record(owner: 8, id: first, millidegrees: 40_000, now: 11))
      XCTAssertFalse(zones.record(owner: 7, id: first, millidegrees: 40_000, now: 9))
      XCTAssertEqual(zones.zone(id: first)?.millidegrees, 66_000)
      XCTAssertEqual(zones.zone(id: first)?.origin, .firmwareTable)
      XCTAssertFalse(zones.remove(owner: 8, id: first))
      XCTAssertTrue(zones.remove(owner: 7, id: first))
      XCTAssertFalse(zones.record(owner: 7, id: first, millidegrees: 40_000, now: 12))
      let replacement = zones.register(
        owner: 8, origin: .sensorDriver, role: .platform,
        fair: 50, serious: 65, critical: 80, staleAfter: 100)
      XCTAssertNotEqual(replacement, 0)
      XCTAssertNotEqual(replacement, first)
      XCTAssertNil(zones.zone(id: first))
    }
  }

  func testEvaluationUsesProvenanceFreshnessAndHandheldSkin() {
    withThermalZones(4) { zones in
      let platform = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: 100)
      let skin = zones.register(
        owner: 8, origin: .sensorDriver, role: .skin,
        fair: 40_000, serious: 55_000, critical: 70_000, staleAfter: 50)
      XCTAssertNotEqual(platform, 0)
      XCTAssertNotEqual(skin, 0)

      let emptyNonHandheld = zones.evaluate(now: 20, handheld: false)
      XCTAssertEqual(emptyNonHandheld.band, .critical)
      XCTAssertFalse(emptyNonHandheld.complete)
      XCTAssertEqual(emptyNonHandheld.zoneCount, 1)
      XCTAssertEqual(emptyNonHandheld.skinZoneCount, 0)
      XCTAssertEqual(emptyNonHandheld.staleCount, 1)
      let emptyHandheld = zones.evaluate(now: 20, handheld: true)
      XCTAssertEqual(emptyHandheld.zoneCount, 2)
      XCTAssertEqual(emptyHandheld.skinZoneCount, 1)
      XCTAssertEqual(emptyHandheld.staleCount, 2)

      XCTAssertTrue(zones.record(owner: 7, id: platform, millidegrees: 60_000, now: 100))
      XCTAssertTrue(zones.record(owner: 8, id: skin, millidegrees: 50_000, now: 100))
      let fair = zones.evaluate(now: 120, handheld: true)
      XCTAssertTrue(fair.complete)
      XCTAssertEqual(fair.band, .fair)
      XCTAssertEqual(fair.staleCount, 0)

      // The skin target is part of handheld policy even while the device is
      // docked, but it is not a thermal constraint of non-handheld hardware.
      XCTAssertTrue(zones.record(owner: 8, id: skin, millidegrees: 75_000, now: 130))
      XCTAssertEqual(zones.evaluate(now: 140, handheld: false).band, .fair)
      let hotSkin = zones.evaluate(now: 140, handheld: true)
      XCTAssertTrue(hotSkin.complete)
      XCTAssertEqual(hotSkin.band, .critical)

      XCTAssertTrue(zones.record(owner: 8, id: skin, millidegrees: 50_000, now: 131))
      let staleSkin = zones.evaluate(now: 182, handheld: true)
      XCTAssertFalse(staleSkin.complete)
      XCTAssertEqual(staleSkin.band, .critical)
      XCTAssertEqual(staleSkin.staleCount, 1)
      let freshAtBoundary = zones.evaluate(now: 181, handheld: true)
      XCTAssertTrue(freshAtBoundary.complete)
      XCTAssertEqual(freshAtBoundary.band, .fair)
    }
  }

  /// An event that says the input changed but supplies no trustworthy
  /// replacement removes the old measurement instead of leaving it fresh.
  /// The zone remains registered, so evaluation fails closed rather than
  /// silently dropping the constraint.
  func testSampleInvalidationFailsClosedWithoutDroppingTheZone() {
    withThermalZones(1) { zones in
      let zone = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: .max)
      XCTAssertNotEqual(zone, 0)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 40_000, now: 10))
      XCTAssertEqual(zones.evaluate(now: 20, handheld: false).band, .nominal)
      XCTAssertFalse(zones.invalidateSample(owner: 8, id: zone))
      XCTAssertTrue(zones.invalidateSample(owner: 7, id: zone))
      let evaluation = zones.evaluate(now: 21, handheld: false)
      XCTAssertEqual(evaluation.band, .critical)
      XCTAssertFalse(evaluation.complete)
      XCTAssertEqual(evaluation.zoneCount, 1)
      XCTAssertNil(zones.zone(id: zone)?.millidegrees)
      XCTAssertNil(zones.zone(id: zone)?.sampledAt)
    }
  }

  /// Firmware threshold changes reuse the same trip derivation as boot:
  /// the measurement survives a valid replacement, while malformed or
  /// foreign input changes nothing.
  func testFirmwareThresholdUpdatePreservesTheSampleAndValidatesInput() throws {
    try withThermalZones(2) { zones in
      let margins = try XCTUnwrap(
        ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
      let initialTrips = [
        try XCTUnwrap(ThermalTrip(kind: .critical, millidegrees: 90_000)),
        try XCTUnwrap(ThermalTrip(kind: .hot, millidegrees: 75_000)),
        try XCTUnwrap(ThermalTrip(kind: .passive, millidegrees: 70_000)),
      ]
      let zone = initialTrips.withUnsafeBufferPointer { trips in
        zones.registerFirmwareZone(
          owner: 7, role: .platform, trips: trips, margins: margins, staleAfter: 100)
      }
      XCTAssertNotEqual(zone, 0)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 75_000, now: 10))
      XCTAssertEqual(zones.evaluate(now: 20, handheld: false).band, .serious)

      let replacementTrips = [
        try XCTUnwrap(ThermalTrip(kind: .critical, millidegrees: 100_000)),
        try XCTUnwrap(ThermalTrip(kind: .hot, millidegrees: 90_000)),
        try XCTUnwrap(ThermalTrip(kind: .passive, millidegrees: 85_000)),
      ]
      let updated = replacementTrips.withUnsafeBufferPointer { trips in
        zones.updateFirmwareThresholds(owner: 7, id: zone, trips: trips, margins: margins)
      }
      XCTAssertTrue(updated)
      XCTAssertEqual(zones.zone(id: zone)?.fair, 85_000)
      XCTAssertEqual(zones.zone(id: zone)?.serious, 90_000)
      XCTAssertEqual(zones.zone(id: zone)?.critical, 100_000)
      XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 75_000)
      XCTAssertEqual(zones.evaluate(now: 20, handheld: false).band, .nominal)

      let empty = UnsafeBufferPointer<ThermalTrip>(start: nil, count: 0)
      XCTAssertFalse(zones.updateFirmwareThresholds(owner: 7, id: zone, trips: empty, margins: margins))
      XCTAssertFalse(
        replacementTrips.withUnsafeBufferPointer { trips in
          zones.updateFirmwareThresholds(owner: 8, id: zone, trips: trips, margins: margins)
        })
      XCTAssertEqual(zones.zone(id: zone)?.critical, 100_000)
    }
  }

  func testGovernorConsumesRegistryEvaluationAndActuatorFailureStaysClosed() throws {
    try withThermalZones(1) { zones in
      let platform = zones.register(
        owner: 7, origin: .sensorDriver, role: .platform,
        fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: 100)
      XCTAssertNotEqual(platform, 0)
      XCTAssertTrue(zones.record(owner: 7, id: platform, millidegrees: 70_000, now: 10))
      let limits = try XCTUnwrap(
        ClusterThermalLimits(
          nominalHz: 3_000, fairHz: 2_500, seriousHz: 1_800, criticalHz: 900,
          windowNs: 1_000, utilityBackgroundNs: 300, userInitiatedNs: 500))
      var governor = ClusterGovernor(limits: limits, now: 10)
      var programmed: [UInt64] = []
      XCTAssertTrue(
        governor.refresh(evaluation: zones.evaluate(now: 20, handheld: false)) {
          programmed.append($0)
          return true
        })
      XCTAssertEqual(programmed, [1_800])
      XCTAssertEqual(governor.band, .serious)
      XCTAssertEqual(governor.maximumHz, 1_800)
      XCTAssertGreaterThan(governor.reserve(.initiated, now: 20, wanted: 100), 0)

      XCTAssertFalse(
        governor.refresh(evaluation: zones.evaluate(now: 200, handheld: false)) { _ in false })
      XCTAssertEqual(governor.band, .critical)
      XCTAssertEqual(governor.maximumHz, 0)
      XCTAssertEqual(governor.reserve(.interactive, now: 201, wanted: 100), 0)
    }
  }

  func testEnumerationAndOwnerTeardownFollowLiveZones() {
    withThermalZones(4) { zones in
      let firmware = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50, serious: 65, critical: 80, staleAfter: 100)
      let sensor = zones.register(
        owner: 8, origin: .sensorDriver, role: .platform,
        fair: 45, serious: 60, critical: 75, staleAfter: 100)
      XCTAssertNotEqual(firmware, 0)
      XCTAssertNotEqual(sensor, 0)
      var seen: [UInt64] = []
      zones.forEachZone { seen.append($0.id) }
      XCTAssertEqual(seen, [firmware, sensor])
      zones.dropOwner(7)
      seen.removeAll()
      zones.forEachZone { seen.append($0.id) }
      XCTAssertEqual(seen, [sensor])
      XCTAssertNil(zones.zone(id: firmware))
      XCTAssertEqual(zones.count, 1)
      zones.dropOwner(8)
      XCTAssertEqual(zones.count, 0)
      XCTAssertEqual(zones.evaluate(now: 0, handheld: false).band, .critical)
    }
  }
}
