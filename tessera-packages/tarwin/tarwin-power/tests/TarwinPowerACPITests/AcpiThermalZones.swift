import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import XCTest

private struct Zone {
  var path: String
  var zone: AcpiThermalZone
  var trips: [ThermalTrip]
}

private func read(_ acpi: inout Firmware, tripCapacity: Int = 16)
  -> Result<[Zone], AcpiThermalFailure>
{
  let trips = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: tripCapacity)
  defer { trips.deallocate() }
  var found: [(AcpiThermalZone, [ThermalTrip])] = []
  let result = acpiThermalZones(&acpi, trips: trips) { zone, trips in
    found.append((zone, Array(trips)))
  }
  return result.map { count in
    XCTAssertEqual(count, found.count)
    return found.map {
      Zone(
        path: String(decoding: acpi.path(of: $0.0.node) ?? [], as: UTF8.self), zone: $0.0,
        trips: $0.1)
    }
  }
}

final class AcpiThermalZoneTests: XCTestCase {
  func testEveryZoneIsHandedOverWithItsTrips() throws {
    var acpi = loaded(x64Table)
    let zones = try read(&acpi).get()
    // In tree order, wherever in the namespace a zone is declared.
    XCTAssertEqual(zones.map(\.path), ["\\_SB_.EC0_.TZ01", "\\_TZ_.TZ00"])
    XCTAssertEqual(zones[0].trips.map(\.kind), [.critical])
    XCTAssertEqual(zones[0].trips.map(\.millidegrees), [100_050])
    XCTAssertEqual(zones[0].zone.pollingMilliseconds, 0)
    XCTAssertEqual(zones[1].trips.map(\.kind), [.critical, .hot, .passive, .active, .active])
    // Tenths of a kelvin become millidegrees Celsius.
    XCTAssertEqual(zones[1].trips.map(\.millidegrees), [105_050, 95_050, 80_050, 70_050, 60_050])
    // `_TZP` is in tenths of a second.
    XCTAssertEqual(zones[1].zone.pollingMilliseconds, 5_000)
    XCTAssertEqual(zones[1].zone.tripCount, 5)
  }

  func testAZonesTemperatureIsItsOwnReading() throws {
    var acpi = loaded(x64Table)
    let zones = try read(&acpi).get()
    XCTAssertEqual(acpiThermalTemperature(&acpi, zone: zones[0].zone.node), 45_050)
    XCTAssertEqual(acpiThermalTemperature(&acpi, zone: zones[1].zone.node), 30_050)
    // A node that is no zone has no temperature.
    XCTAssertNil(acpiThermalTemperature(&acpi, zone: acpi.root))
  }

  func testANamespaceWithoutZonesHasNone() throws {
    var acpi = loaded(armTable)
    XCTAssertEqual(try read(&acpi).get().count, 0)
  }

  func testAZoneThatCannotBeReadFailsTheWholeRead() {
    // The scope's `_TMP` is not the zone's.
    var noTemperature = loaded(zoneNotempTable)
    XCTAssertEqual(read(&noTemperature).failure, .malformedZone)
    // A good zone before one whose trip is no temperature.
    var badTrip = loaded(zoneBadtripTable)
    XCTAssertEqual(read(&badTrip).failure, .malformedZone)
    // A trip method that fails.
    var failing = loaded(zoneFailingTable)
    XCTAssertEqual(read(&failing).failure, .evaluation)
    // A polling period that does not fit in milliseconds.
    var polling = loaded(zonePollingTable)
    XCTAssertEqual(read(&polling).failure, .malformedZone)
    // More trips than the scratch holds.
    var acpi = loaded(x64Table)
    XCTAssertEqual(read(&acpi, tripCapacity: 4).failure, .capacity)
    XCTAssertNil(read(&acpi, tripCapacity: 5).failure)
  }

  func testAFailingTemperatureIsNoSample() {
    var failing = loaded(zoneFailingTable)
    let zone = failing.lookup(Array("\\_TZ.TZ00".utf8))!
    XCTAssertNil(acpiThermalTemperature(&failing, zone: zone))
  }

  /// The zones go into the kernel's thermal policy as firmware zones: the
  /// thresholds come from the trips, the freshness window from `_TZP`, the
  /// samples from `_TMP`, and a zone past its `_HOT` raises the band.
  func testDecodedZonesDriveTheThermalPolicy() throws {
    var acpi = loaded(x64Table)
    let tripScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 16)
    let slots = UnsafeMutableBufferPointer<ThermalZoneSlot>.allocate(capacity: 4)
    slots.initialize(repeating: ThermalZoneSlot())
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
    buckets.initialize(repeating: -1)
    defer {
      tripScratch.deallocate()
      slots.deallocate()
      buckets.deallocate()
    }
    var zones = ThermalZones(slots: slots, ownerBuckets: buckets)!
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    var registered: [(id: UInt64, node: AcpiNodeID, window: UInt64)] = []
    let count = try acpiThermalZones(&acpi, trips: tripScratch) { zone, trips in
      let window = thermalFreshnessWindow(
        pollingMilliseconds: zone.pollingMilliseconds, missedPolls: 3)!
      let id = zones.registerFirmwareZone(
        owner: 1, role: .platform, trips: trips, margins: margins, staleAfter: window)
      registered.append((id, zone.node, window))
    }.get()
    XCTAssertEqual(count, 2)
    XCTAssertFalse(registered.map(\.id).contains(0))
    XCTAssertEqual(zones.zone(id: registered[1].id)?.origin, .firmwareTable)
    // The polled zone goes stale; the one that reports by Notify does not.
    XCTAssertLessThan(registered[1].window, registered[0].window)

    for zone in registered {
      let reading = try XCTUnwrap(acpiThermalTemperature(&acpi, zone: zone.node))
      XCTAssertTrue(zones.record(owner: 1, id: zone.id, millidegrees: reading, now: 1))
    }
    let cool = zones.evaluate(now: 2, handheld: false)
    XCTAssertTrue(cool.complete)
    XCTAssertEqual(cool.band, .nominal)
    // Past the firmware's `_HOT` the zone is Serious.
    XCTAssertTrue(zones.record(owner: 1, id: registered[1].id, millidegrees: 96_000, now: 3))
    XCTAssertEqual(zones.evaluate(now: 4, handheld: false).band, .serious)
  }

  /// A zone costs its own objects: 4,096 zones take about 16 times as long
  /// as 256, the read and the temperature poll alike.
  func testTheReadAndThePollScaleWithTheZones() throws {
    func nanosecondsPerZone(_ count: Int) throws -> (read: Double, poll: Double) {
      var best = (read: Double.infinity, poll: Double.infinity)
      for _ in 0..<3 {
        var acpi = loaded(thermalZoneBlock(count: count))
        var start = timespec()
        var middle = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let zones = try read(&acpi).get()
        clock_gettime(CLOCK_MONOTONIC, &middle)
        var sum = 0
        for zone in zones { sum += acpiThermalTemperature(&acpi, zone: zone.zone.node) ?? 0 }
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(zones.count, count)
        XCTAssertEqual(zones.last?.trips.count, 3)
        XCTAssertEqual(sum, 30_050 * count)
        func elapsed(_ from: timespec, _ to: timespec) -> Double {
          (Double(to.tv_sec - from.tv_sec) * 1e9 + Double(to.tv_nsec - from.tv_nsec))
            / Double(count)
        }
        // The read's time here includes the test's copy of each zone.
        best.read = min(best.read, elapsed(start, middle))
        best.poll = min(best.poll, elapsed(middle, end))
      }
      return best
    }
    let small = try nanosecondsPerZone(256)
    let large = try nanosecondsPerZone(4_096)
    print(
      "ACPI thermal zones: read \(small.read) ns/zone at 256, \(large.read) at 4,096;",
      "poll \(small.poll) ns/zone at 256, \(large.poll) at 4,096")
    XCTAssertLessThan(large.read, max(small.read, 50) * 8)
    XCTAssertLessThan(large.poll, max(small.poll, 50) * 8)
  }
}
