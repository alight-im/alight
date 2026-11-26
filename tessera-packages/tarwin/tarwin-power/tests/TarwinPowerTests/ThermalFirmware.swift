import TarwinPower
import XCTest

final class ThermalFirmwareTests: XCTestCase {
  private let margins = ThermalTripMargins(seriousBelowCritical: 10_000, fairBelowSerious: 15_000)!

  private func thresholds(_ trips: [(ThermalTripKind, Int)]) -> ThermalThresholds? {
    let table = trips.map { ThermalTrip(kind: $0.0, millidegrees: $0.1)! }
    return table.withUnsafeBufferPointer {
      thermalThresholds(fromFirmwareTrips: $0, margins: margins)
    }
  }

  func testFullTripTableMapsOntoTheThreeThresholds() {
    let result = thresholds([
      (.active, 45_000), (.passive, 70_000), (.hot, 90_000), (.critical, 105_000),
    ])
    XCTAssertEqual(result?.fair, 70_000)
    XCTAssertEqual(result?.serious, 90_000)
    XCTAssertEqual(result?.critical, 105_000)
  }

  func testOrderOfTheTableDoesNotMatterAndLowestTripOfAKindWins() {
    let forward = thresholds([
      (.passive, 60_000), (.passive, 75_000), (.hot, 85_000), (.hot, 95_000),
      (.critical, 100_000), (.critical, 110_000),
    ])
    let backward = thresholds([
      (.critical, 110_000), (.critical, 100_000), (.hot, 95_000), (.hot, 85_000),
      (.passive, 75_000), (.passive, 60_000),
    ])
    XCTAssertEqual(forward, backward)
    XCTAssertEqual(forward?.critical, 100_000)
    XCTAssertEqual(forward?.serious, 85_000)
    XCTAssertEqual(forward?.fair, 60_000)
  }

  func testMissingTripsAreDerivedBelowTheNextThreshold() {
    let onlyCritical = thresholds([(.critical, 100_000)])!
    XCTAssertEqual(onlyCritical.critical, 100_000)
    XCTAssertEqual(onlyCritical.critical - onlyCritical.serious, margins.seriousBelowCritical)
    XCTAssertEqual(onlyCritical.serious - onlyCritical.fair, margins.fairBelowSerious)

    // A hot trip without a critical one is the shutdown point of that table.
    let onlyHot = thresholds([(.passive, 60_000), (.hot, 95_000)])!
    XCTAssertEqual(onlyHot.critical, 95_000)
    XCTAssertEqual(onlyHot.critical - onlyHot.serious, margins.seriousBelowCritical)
    XCTAssertEqual(onlyHot.fair, 60_000)

    // A passive trip at or above the serious threshold cannot be Fair.
    let latePassive = thresholds([(.passive, 99_000), (.critical, 100_000)])!
    XCTAssertLessThan(latePassive.fair, latePassive.serious)
    XCTAssertLessThan(latePassive.serious, latePassive.critical)

    // A hot trip at or above critical does not make Serious.
    let lateHot = thresholds([(.hot, 100_000), (.critical, 100_000)])!
    XCTAssertLessThan(lateHot.serious, lateHot.critical)
  }

  func testFanTripsNeverLowerThrottlingThresholds() {
    let withFans = thresholds([(.active, 40_000), (.active, 50_000), (.critical, 100_000)])
    XCTAssertEqual(withFans, thresholds([(.critical, 100_000)]))
    // A table with nothing but a fan trip still fails closed at that trip.
    XCTAssertEqual(thresholds([(.active, 50_000)])?.critical, 50_000)
  }

  func testImpossibleTablesHaveNoThresholds() {
    XCTAssertNil(thresholds([]))
    XCTAssertNil(ThermalTrip(kind: .critical, millidegrees: -300_000))
    // Derived thresholds may not fall below absolute zero.
    XCTAssertNil(thresholds([(.critical, -270_000)]))
    XCTAssertNil(ThermalTripMargins(seriousBelowCritical: 0, fairBelowSerious: 1))
    XCTAssertNil(ThermalTripMargins(seriousBelowCritical: 1, fairBelowSerious: -1))
  }

  func testACPITemperaturesAreTenthsOfAKelvin() {
    // 373.15 K is 100 °C; 273.15 K is 0 °C.
    XCTAssertEqual(ThermalTrip(kind: .critical, deciKelvin: 3_732)?.millidegrees, 100_050)
    XCTAssertEqual(
      ThermalTrip(kind: .passive, deciKelvin: 2_732)!.millidegrees
        - ThermalTrip(kind: .passive, deciKelvin: 2_731)!.millidegrees, 100)
    XCTAssertNotNil(ThermalTrip(kind: .passive, deciKelvin: 0))
    XCTAssertEqual(
      ThermalTrip(kind: .hot, deciKelvin: 3_632),
      ThermalTrip(kind: .hot, millidegrees: 90_050))
  }

  func testFreshnessWindowFollowsThePollingPeriod() {
    XCTAssertNil(thermalFreshnessWindow(pollingMilliseconds: 100, missedPolls: 0))
    XCTAssertEqual(thermalFreshnessWindow(pollingMilliseconds: 0, missedPolls: 3), .max)
    let one = thermalFreshnessWindow(pollingMilliseconds: 250, missedPolls: 1)!
    let three = thermalFreshnessWindow(pollingMilliseconds: 250, missedPolls: 3)!
    XCTAssertEqual(one, 250_000_000)
    XCTAssertEqual(three, 3 * one)
    XCTAssertEqual(thermalFreshnessWindow(pollingMilliseconds: .max, missedPolls: .max), .max)
  }

  func testFirmwareZoneRegistersAndDrivesTheBand() {
    withThermalZones(2) { zones in
      let table = [
        ThermalTrip(kind: .passive, millidegrees: 70_000)!,
        ThermalTrip(kind: .hot, millidegrees: 90_000)!,
        ThermalTrip(kind: .critical, millidegrees: 105_000)!,
      ]
      let window = thermalFreshnessWindow(pollingMilliseconds: 1_000, missedPolls: 2)!
      let id = table.withUnsafeBufferPointer {
        zones.registerFirmwareZone(
          owner: 7, role: .platform, trips: $0, margins: margins, staleAfter: window)
      }
      XCTAssertNotEqual(id, 0)
      XCTAssertEqual(zones.zone(id: id)?.origin, .firmwareTable)

      XCTAssertTrue(zones.record(owner: 7, id: id, millidegrees: 50_000, now: 10))
      XCTAssertEqual(zones.evaluate(now: 11, handheld: false).band, .nominal)
      XCTAssertTrue(zones.record(owner: 7, id: id, millidegrees: 70_000, now: 20))
      XCTAssertEqual(zones.evaluate(now: 21, handheld: false).band, .fair)
      XCTAssertTrue(zones.record(owner: 7, id: id, millidegrees: 90_000, now: 30))
      XCTAssertEqual(zones.evaluate(now: 31, handheld: false).band, .serious)
      XCTAssertTrue(zones.record(owner: 7, id: id, millidegrees: 105_000, now: 40))
      XCTAssertEqual(zones.evaluate(now: 41, handheld: false).band, .critical)
      // A sample older than two polling periods no longer counts.
      XCTAssertTrue(zones.record(owner: 7, id: id, millidegrees: 50_000, now: 50))
      XCTAssertEqual(zones.evaluate(now: 50 + window + 1, handheld: false).band, .critical)

      let empty: [ThermalTrip] = []
      XCTAssertEqual(
        empty.withUnsafeBufferPointer {
          zones.registerFirmwareZone(
            owner: 7, role: .platform, trips: $0, margins: margins, staleAfter: window)
        }, 0)
      XCTAssertEqual(zones.count, 1)
    }
  }

  /// A firmware table's zone and its poll are one boot registration: the
  /// period becomes Boot-time nanoseconds, the freshness window follows it,
  /// and a full poll table does not leave the zone half-registered.
  func testFirmwareZoneRegistrationInstallsThePollAndRollsBackWhenFull() {
    withThermalZones(3) { zones in
      withThermalPoll(1) { poll in
        let table = [
          ThermalTrip(kind: .passive, millidegrees: 70_000)!,
          ThermalTrip(kind: .hot, millidegrees: 90_000)!,
          ThermalTrip(kind: .critical, millidegrees: 105_000)!,
        ]
        let zone = table.withUnsafeBufferPointer {
          poll.registerFirmwareZone(
            zones: &zones, owner: 7, role: .platform, trips: $0, margins: margins,
            pollingMilliseconds: 250, missedPolls: 3, firstDue: 100)
        }
        XCTAssertNotEqual(zone, 0)
        XCTAssertEqual(zones.zone(id: zone)?.staleAfter, 750_000_000)
        XCTAssertEqual(
          poll.registration(zone: zone),
          ThermalPollRegistration(zone: zone, owner: 7, period: 250_000_000, due: 100))

        let batch = poll.sampleDue(zones: &zones, now: 100, limit: 1) { sampledZone, owner in
          XCTAssertEqual(sampledZone, zone)
          XCTAssertEqual(owner, 7)
          return 50_000
        }
        XCTAssertEqual(batch.recorded, 1)
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 50_000)
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 100)
        XCTAssertEqual(poll.nextDue, 250_000_100)

        // The one poll slot is occupied. The second zone may not remain in
        // the zone registry without the poll its firmware period requires.
        let rejected = table.withUnsafeBufferPointer {
          poll.registerFirmwareZone(
            zones: &zones, owner: 7, role: .platform, trips: $0, margins: margins,
            pollingMilliseconds: 250, missedPolls: 3, firstDue: 100)
        }
        XCTAssertEqual(rejected, 0)
        XCTAssertEqual(zones.count, 1)
        XCTAssertEqual(poll.count, 1)

        XCTAssertEqual(
          table.withUnsafeBufferPointer {
            poll.registerFirmwareZone(
              zones: &zones, owner: 7, role: .platform, trips: $0, margins: margins,
              pollingMilliseconds: 250, missedPolls: 0, firstDue: 100)
          }, 0)
        XCTAssertEqual(zones.count, 1)
        XCTAssertEqual(poll.count, 1)
      }
    }
  }

  /// Firmware's zero polling period means the sensor reports by event. The
  /// zone still has firmware provenance, but no poll entry and no age-out.
  func testEventDrivenFirmwareZoneHasNoPollEntry() {
    withThermalZones(1) { zones in
      withThermalPoll(1) { poll in
        let table = [ThermalTrip(kind: .critical, millidegrees: 105_000)!]
        let zone = table.withUnsafeBufferPointer {
          poll.registerFirmwareZone(
            zones: &zones, owner: 7, role: .platform, trips: $0, margins: margins,
            pollingMilliseconds: 0, missedPolls: 3, firstDue: 100)
        }
        XCTAssertNotEqual(zone, 0)
        XCTAssertEqual(zones.zone(id: zone)?.origin, .firmwareTable)
        XCTAssertEqual(zones.zone(id: zone)?.staleAfter, .max)
        XCTAssertEqual(poll.count, 0)
        XCTAssertNil(poll.registration(zone: zone))
      }
    }
  }

  func testThrottlePercentReportsTheWithheldShareOfNominal() {
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 3_000, nominalHz: 3_000), 0)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 4_000, nominalHz: 3_000), 0)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 1_500, nominalHz: 3_000), 50)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 0, nominalHz: 3_000), 100)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 0, nominalHz: 0), 100)
    // Any cap below nominal is visible, and huge frequencies do not overflow.
    XCTAssertEqual(thermalThrottlePercent(maximumHz: 2_999, nominalHz: 3_000), 1)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: .max - 1, nominalHz: .max), 1)
    XCTAssertEqual(thermalThrottlePercent(maximumHz: .max / 2, nominalHz: .max), 51)

    let limits = ClusterThermalLimits(
      nominalHz: 2_000, fairHz: 1_500, seriousHz: 1_000, criticalHz: 500, windowNs: 100,
      utilityBackgroundNs: 10, userInitiatedNs: 50)!
    var governor = ClusterGovernor(limits: limits, now: 0)
    // Before any cap is programmed the cluster may not run: fully throttled.
    XCTAssertEqual(governor.throttlePercent, 100)
    var previous: UInt32 = 0
    for temperature in [10, 55, 70, 90] {
      let zone = ThermalZone(millidegrees: temperature, fair: 50, serious: 65, critical: 80)
      XCTAssertTrue(
        governor.refresh(zones: [zone], skin: nil, handheld: false, fresh: true) { _ in true })
      XCTAssertGreaterThanOrEqual(governor.throttlePercent, previous)
      XCTAssertEqual(
        governor.throttlePercent,
        thermalThrottlePercent(maximumHz: governor.maximumHz, nominalHz: limits.nominal))
      previous = governor.throttlePercent
    }
    XCTAssertGreaterThan(previous, 0)
    XCTAssertFalse(
      governor.refresh(zones: [], skin: nil, handheld: false, fresh: true) { _ in false })
    XCTAssertEqual(governor.throttlePercent, 100)
  }

  /// The share is the full-width quotient, whatever the operands' size.
  func testScaledShareAgreesWithFullWidthDivision() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    var cases: [(UInt64, UInt64, UInt64)] = [
      (0, 1, 100), (1, 1, 100), (.max, .max, .max), (.max - 1, .max, 1_000_000_000),
      (1, .max, .max), (1 << 63, .max, 3), (5, 7, 0),
    ]
    for _ in 0..<20_000 {
      let whole = next() >> (next() % 64)
      guard whole != 0 else { continue }
      cases.append((next() % (whole == .max ? whole : whole + 1), whole, next() >> (next() % 64)))
    }
    for (part, whole, scale) in cases {
      let expected = whole.dividingFullWidth(part.multipliedFullWidth(by: scale)).quotient
      XCTAssertEqual(scaledShare(part, of: whole, scale: scale), expected, "\(part) \(whole) \(scale)")
    }
    XCTAssertEqual(scaledShare(8, of: 7, scale: 100), 0)
    XCTAssertEqual(scaledShare(1, of: 0, scale: 100), 0)
  }
}
