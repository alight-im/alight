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

// A thermal zone object holding `body`, encoded inline over the wake*
// helpers of AcpiDeviceWake.swift: the ThermalZone opcode is 0x5b 0x85.
private func wakeThermalZone(_ name: String, _ body: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4)
  return [0x5b, 0x85] + wakePackageLength(Array(name.utf8) + body)
}

private func zoneBlock(_ zones: [UInt8]) -> [UInt8] {
  wakeDefinitionBlock(zones)
}

private func baseZoneBody() -> [UInt8] {
  wakeName("_TMP", wakeInteger(3_032)) + wakeName("_CRT", wakeInteger(3_782))
}

final class AcpiThermalZoneTests: XCTestCase {
  /// `_RTV` zero and absent `_RTV`/`_NTT` are the absolute-temperature
  /// defaults; a nonzero `_RTV` flags the zone relative, and `_NTT` decodes
  /// as decikelvin of change.
  func testRelativeValuesAndNotificationThresholdDecode() throws {
    let relative = wakeThermalZone(
      "TZ00",
      baseZoneBody() + wakeName("_RTV", wakeInteger(1)) + wakeName("_NTT", wakeInteger(40)))
    let absolute = wakeThermalZone(
      "TZ01",
      baseZoneBody() + wakeName("_RTV", wakeInteger(0)))
    let unstated = wakeThermalZone("TZ02", baseZoneBody())
    var acpi = loaded(zoneBlock(relative + absolute + unstated))
    let zones = try read(&acpi).get()
    XCTAssertEqual(zones.count, 3)
    XCTAssertTrue(zones[0].zone.relativeTemperatures)
    XCTAssertEqual(zones[0].zone.notificationDeciKelvin, 40)
    XCTAssertFalse(zones[1].zone.relativeTemperatures)
    XCTAssertNil(zones[1].zone.notificationDeciKelvin)
    XCTAssertFalse(zones[2].zone.relativeTemperatures)
    XCTAssertNil(zones[2].zone.notificationDeciKelvin)
  }

  /// A non-integer `_RTV` cannot state the values' basis and a zero `_NTT`
  /// is no granularity; either fails the zone closed rather than letting
  /// its samples be read as absolute temperatures.
  func testMalformedBasisObjectsFailTheZoneClosed() {
    for extra in [
      wakeName("_RTV", wakeString("rel")), wakeName("_NTT", wakeInteger(0)),
      wakeName("_NTT", wakeString("4")),
    ] {
      var acpi = loaded(zoneBlock(wakeThermalZone("TZ00", baseZoneBody() + extra)))
      XCTAssertEqual(read(&acpi).failure, .malformedZone)
    }
  }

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

private func withThermalEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiThermalEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiThermalEventSlot](repeating: AcpiThermalEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var zoneBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try zoneBuckets.withUnsafeMutableBufferPointer { zoneBuffer in
        var table = AcpiThermalEventTable(
          slots: slotBuffer, nodeBuckets: nodeBuffer, zoneBuckets: zoneBuffer)!
        return try body(&table)
      }
    }
  }
}

private func withZoneRegistry<Result>(
  _ capacity: Int, _ body: (inout ThermalZones) throws -> Result
) throws -> Result {
  var slots = [ThermalZoneSlot](repeating: ThermalZoneSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var ownerBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try ownerBuckets.withUnsafeMutableBufferPointer { ownerBuffer in
      var zones = ThermalZones(slots: slotBuffer, ownerBuckets: ownerBuffer)!
      return try body(&zones)
    }
  }
}

final class AcpiThermalEventTests: XCTestCase {
  /// Notify 0x80 is the event-driven zone's measurement channel: the router
  /// reads that zone's `_TMP` and records it under the firmware owner.
  func testTemperatureNotifyRecordsTheZonesOwnReading() throws {
    var acpi = loaded(x64Table)
    let decoded = try read(&acpi).get()
    let eventZone = decoded[0]
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    let tripScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 16)
    defer { tripScratch.deallocate() }
    try withZoneRegistry(2) { zones in
      let zone = eventZone.trips.withUnsafeBufferPointer { trips in
        zones.registerFirmwareZone(
          owner: 7, role: .platform, trips: trips, margins: margins, staleAfter: .max)
      }
      XCTAssertNotEqual(zone, 0)
      try withThermalEventTable(2) { table in
        XCTAssertTrue(table.bind(node: eventZone.zone.node, owner: 7, zone: zone))
        let outcome = table.notify(
          &acpi, node: eventZone.zone.node, value: 0x80, zones: &zones,
          trips: tripScratch, margins: margins, now: 10)
        XCTAssertEqual(outcome, .sampleRecorded(zone: zone, millidegrees: 45_050))
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 45_050)
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 10)
        XCTAssertEqual(
          table.notify(
            &acpi, node: acpi.root, value: 0x80, zones: &zones,
            trips: tripScratch, margins: margins, now: 11), .unboundNode)
        XCTAssertEqual(
          table.notify(
            &acpi, node: eventZone.zone.node, value: 0xf0, zones: &zones,
            trips: tripScratch, margins: margins, now: 11), .unsupportedNotify(0xf0))
        XCTAssertEqual(
          table.notify(
            &acpi, node: eventZone.zone.node, value: 0x80, zones: &zones,
            trips: tripScratch, margins: margins, now: 9), .sampleRecordRefused(zone: zone))
        XCTAssertEqual(zones.zone(id: zone)?.sampledAt, 10)
        XCTAssertTrue(zones.remove(owner: 7, id: zone))
        XCTAssertEqual(
          table.notify(
            &acpi, node: eventZone.zone.node, value: 0x80, zones: &zones,
            trips: tripScratch, margins: margins, now: 12), .staleBinding(zone: zone))
      }
    }
  }

  /// Notify 0x81 re-reads the zone's live trip objects rather than freezing
  /// the boot table. The measurement survives because only the thresholds
  /// changed.
  func testThresholdNotifyRereadsTripsAndPreservesTheSample() throws {
    var acpi = loaded(x64Table)
    let decoded = try read(&acpi).get()
    let eventZone = decoded[1]
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    let tripScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 4)
    defer { tripScratch.deallocate() }
    try withZoneRegistry(2) { zones in
      // Start with a stale critical-only shape. Firmware's replacement table
      // has hot and passive trips, so the update is observable in all three
      // derived thresholds even though this fixture's objects are constant.
      let staleTrips = eventZone.trips.filter { $0.kind == .critical }
      let zone = staleTrips.withUnsafeBufferPointer { trips in
        zones.registerFirmwareZone(
          owner: 7, role: .platform, trips: trips, margins: margins, staleAfter: .max)
      }
      XCTAssertNotEqual(zone, 0)
      XCTAssertEqual(zones.zone(id: zone)?.serious, 100_050)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 30_050, now: 10))
      let scratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 16)
      defer { scratch.deallocate() }
      try withThermalEventTable(2) { table in
        XCTAssertTrue(table.bind(node: eventZone.zone.node, owner: 7, zone: zone))
        let outcome = table.notify(
          &acpi, node: eventZone.zone.node, value: 0x81, zones: &zones,
          trips: scratch, margins: margins, now: 11)
        XCTAssertEqual(outcome, .thresholdsUpdated(zone: zone, tripCount: 5))
        XCTAssertEqual(zones.zone(id: zone)?.fair, 80_050)
        XCTAssertEqual(zones.zone(id: zone)?.serious, 95_050)
        XCTAssertEqual(zones.zone(id: zone)?.critical, 105_050)
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 30_050)
      }
    }
  }

  /// A temperature event whose replacement measurement fails contradicts the
  /// old value. The router keeps the zone but invalidates its sample, so the
  /// next evaluation is the fail-closed incomplete-input answer.
  func testFailedTemperatureNotifyInvalidatesTheOldSample() throws {
    var acpi = loaded(zoneFailingTable)
    let node = try XCTUnwrap(acpi.lookup(Array("\\_TZ.TZ00".utf8)))
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    let tripScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 16)
    defer { tripScratch.deallocate() }
    try withZoneRegistry(1) { zones in
      let zone = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: .max)
      XCTAssertNotEqual(zone, 0)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 40_000, now: 10))
      try withThermalEventTable(1) { table in
        XCTAssertTrue(table.bind(node: node, owner: 7, zone: zone))
        let outcome = table.notify(
          &acpi, node: node, value: 0x80, zones: &zones,
          trips: tripScratch, margins: margins, now: 11)
        XCTAssertEqual(outcome, .sampleInvalidated(zone: zone))
        XCTAssertNil(zones.zone(id: zone)?.millidegrees)
        let evaluation = zones.evaluate(now: 12, handheld: false)
        XCTAssertEqual(evaluation.band, .critical)
        XCTAssertFalse(evaluation.complete)
      }
    }
  }

  /// A threshold event whose replacement table cannot be represented is also
  /// contradictory input. Old thresholds and temperatures are not silently
  /// retained as fresh evidence.
  func testFailedThresholdNotifyInvalidatesTheOldSample() throws {
    var acpi = loaded(x64Table)
    let decoded = try read(&acpi).get()
    let eventZone = decoded[1]
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    let shortScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 4)
    defer { shortScratch.deallocate() }
    try withZoneRegistry(1) { zones in
      let zone = eventZone.trips.withUnsafeBufferPointer { trips in
        zones.registerFirmwareZone(
          owner: 7, role: .platform, trips: trips, margins: margins, staleAfter: .max)
      }
      XCTAssertNotEqual(zone, 0)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 30_050, now: 10))
      try withThermalEventTable(1) { table in
        XCTAssertTrue(table.bind(node: eventZone.zone.node, owner: 7, zone: zone))
        let outcome = table.notify(
          &acpi, node: eventZone.zone.node, value: 0x81, zones: &zones,
          trips: shortScratch, margins: margins, now: 11)
        XCTAssertEqual(outcome, .thresholdUpdateInvalidated(zone: zone))
        XCTAssertNil(zones.zone(id: zone)?.millidegrees)
        XCTAssertEqual(zones.evaluate(now: 12, handheld: false).band, .critical)
      }
    }
  }

  /// Binding validation rejects duplicate node/zone routes without disturbing
  /// the live route, and unbinding removes exactly that zone's route.
  func testEventBindingValidationAndUnbind() throws {
    var acpi = loaded(x64Table)
    let decoded = try read(&acpi).get()
    try withThermalEventTable(2) { table in
      XCTAssertTrue(table.bind(node: decoded[0].zone.node, owner: 7, zone: 101))
      XCTAssertFalse(table.bind(node: decoded[0].zone.node, owner: 7, zone: 102))
      XCTAssertFalse(table.bind(node: decoded[1].zone.node, owner: 7, zone: 101))
      XCTAssertTrue(table.bind(node: decoded[1].zone.node, owner: 8, zone: 102))
      XCTAssertFalse(table.bind(node: acpi.root, owner: 8, zone: 103))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.binding(node: decoded[0].zone.node)?.zone, 101)
      XCTAssertEqual(table.binding(zone: 102)?.node, decoded[1].zone.node)
      XCTAssertTrue(table.unbind(zone: 101))
      XCTAssertNil(table.binding(node: decoded[0].zone.node))
      XCTAssertEqual(table.count, 1)
      XCTAssertFalse(table.unbind(zone: 101))
    }
  }

  /// Notify 0x82 and 0x83 are meaningful firmware evidence even though
  /// Tarwin's zone registry does not own cooling-device or relationship
  /// attachments.
  func testDeviceAssociationNotifyIsRoutedWithoutMutatingThermalInput() throws {
    var acpi = loaded(x64Table)
    let decoded = try read(&acpi).get()
    let margins = try XCTUnwrap(
      ThermalTripMargins(seriousBelowCritical: 5_000, fairBelowSerious: 5_000))
    let scratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 16)
    defer { scratch.deallocate() }
    try withZoneRegistry(1) { zones in
      let zone = zones.register(
        owner: 7, origin: .firmwareTable, role: .platform,
        fair: 50_000, serious: 65_000, critical: 80_000, staleAfter: .max)
      XCTAssertTrue(zones.record(owner: 7, id: zone, millidegrees: 30_050, now: 10))
      try withThermalEventTable(1) { table in
        XCTAssertTrue(table.bind(node: decoded[1].zone.node, owner: 7, zone: zone))
        XCTAssertEqual(
          table.notify(
            &acpi, node: decoded[1].zone.node, value: 0x82, zones: &zones,
            trips: scratch, margins: margins, now: 11),
          .deviceAssociationsChanged(zone: zone))
        XCTAssertEqual(
          table.notify(
            &acpi, node: decoded[1].zone.node, value: 0x83, zones: &zones,
            trips: scratch, margins: margins, now: 12),
          .thermalRelationshipsChanged(zone: zone))
        XCTAssertEqual(zones.zone(id: zone)?.millidegrees, 30_050)
      }
    }
  }

  /// Event dispatch is interrupt-path lookup work. The fixed node hash keeps
  /// the last zone's lookup level when the machine's zone count grows; a scan
  /// of registrations or empty slots diverges.
  func testEventLookupCostDoesNotGrowWithZoneCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      var acpi = loaded(thermalZoneBlock(count: count))
      let decoded = try read(&acpi).get()
      XCTAssertEqual(decoded.count, count)
      return try withThermalEventTable(count) { table in
        for (index, zone) in decoded.enumerated() {
          XCTAssertTrue(table.bind(node: zone.zone.node, owner: 1, zone: UInt64(index + 1)))
        }
        // A fixed spread of nodes avoids letting one random collision chain
        // decide the comparison; 1,280 lookups are enough to measure the
        // chain walk rather than the clock.
        let strideBy = max(1, count / 64)
        var targets: [AcpiNodeID] = []
        for index in Swift.stride(from: 0, to: count, by: strideBy) {
          targets.append(decoded[index].zone.node)
        }
        var best = UInt64.max
        for _ in 0..<5 {
          let start = nanoseconds()
          var found = 0
          for _ in 0..<20 {
            for target in targets {
              if table.binding(node: target) != nil { found += 1 }
            }
          }
          let elapsed = nanoseconds() - start
          XCTAssertEqual(found, targets.count * 20)
          best = min(best, elapsed)
        }
        return Double(best) / Double(targets.count * 20)
      }
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("ACPI thermal event lookup: \(small) ns at 64 zones, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }
}
