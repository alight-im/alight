import KCore
import TarwinPower
import TarwinPowerFirmware
import XCTest

private struct Zone: Equatable {
  var name: String
  var zone: DeviceTreeThermalZone
  var trips: [ThermalTrip]
}

private func read(_ root: TreeNode, tripCapacity: Int = 8)
  -> Result<[Zone], DeviceTreeThermalFailure>
{
  let blob = flatten(root)
  let trips = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: tripCapacity)
  defer { trips.deallocate() }
  var zones: [Zone] = []
  let result = deviceTreeThermalZones(blob, trips: trips) { zone, trips in
    let name = blob.bytes[Int(zone.nameOffset)..<Int(zone.nameOffset + zone.nameLength)]
    zones.append(Zone(name: String(decoding: name, as: UTF8.self), zone: zone, trips: Array(trips)))
  }
  return result.map {
    XCTAssertEqual($0, zones.count)
    return zones
  }
}

private func trip(_ name: String, _ millidegrees: Int32, _ type: String) -> TreeNode {
  TreeNode(
    name,
    [
      ("temperature", .cells([UInt32(bitPattern: millidegrees)])),
      ("hysteresis", .cells([2_000])),
      ("type", .text(type)),
    ])
}

private func thermalZoneNode(
  _ name: String, polling: UInt32? = 1_000, passive: UInt32? = 250, sensor: [UInt32] = [5, 1],
  trips: [TreeNode], status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("thermal-sensors", .cells(sensor))]
  if let polling { properties.append(("polling-delay", .cells([polling]))) }
  if let passive { properties.append(("polling-delay-passive", .cells([passive]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(
    name, properties,
    [
      TreeNode("trips", [], trips),
      TreeNode(
        "cooling-maps", [],
        [TreeNode("map0", [("trip", .cells([9])), ("cooling-device", .cells([1, 0, 4]))])]),
    ])
}

private func board(_ zones: [TreeNode]) -> TreeNode {
  TreeNode(
    "", [],
    [
      TreeNode("cpus", [("#address-cells", .cells([1]))]),
      TreeNode("thermal-zones", [], zones),
      TreeNode("soc", [], [TreeNode("tsens@1000", [("#thermal-sensor-cells", .cells([1]))])]),
    ])
}

final class DeviceTreeThermalZoneTests: XCTestCase {
  private func phone() -> TreeNode {
    board([
      thermalZoneNode(
        "cpu-thermal",
        trips: [
          trip("alert", 75_000, "passive"), trip("hot", 90_000, "hot"),
          trip("crit", 105_000, "critical"),
        ]),
      thermalZoneNode(
        "skin-thermal", polling: nil, passive: nil, sensor: [6],
        trips: [trip("warm", 41_000, "passive"), trip("crit", 48_000, "critical")]),
      thermalZoneNode("fan-thermal", trips: [trip("fan", 50_000, "active")], status: "disabled"),
    ])
  }

  func testEveryEnabledZoneIsHandedOverWithItsTripsInTreeOrder() throws {
    let zones = try read(phone()).get()
    XCTAssertEqual(zones.map(\.name), ["cpu-thermal", "skin-thermal"])
    XCTAssertEqual(
      zones[0].trips,
      [
        ThermalTrip(kind: .passive, millidegrees: 75_000)!,
        ThermalTrip(kind: .hot, millidegrees: 90_000)!,
        ThermalTrip(kind: .critical, millidegrees: 105_000)!,
      ])
    XCTAssertEqual(zones[0].zone.tripCount, 3)
    XCTAssertEqual(zones[0].zone.pollingMilliseconds, 1_000)
    XCTAssertEqual(zones[0].zone.passivePollingMilliseconds, 250)
    XCTAssertEqual(zones[0].zone.sensorHandle, 5)
    XCTAssertEqual(zones[0].zone.sensorChannel, 1)
    // No polling properties and a sensor without a specifier.
    XCTAssertEqual(zones[1].zone.pollingMilliseconds, 0)
    XCTAssertEqual(zones[1].zone.sensorHandle, 6)
    XCTAssertEqual(zones[1].zone.sensorChannel, 0)
    XCTAssertEqual(zones[1].trips.map(\.millidegrees), [41_000, 48_000])
  }

  func testAZoneIsFoundByItsNodeName() throws {
    let blob = flatten(phone())
    let trips = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 8)
    defer { trips.deallocate() }
    var skin = 0
    _ = deviceTreeThermalZones(blob, trips: trips) { zone, _ in
      if zone.isNamed("skin-thermal", in: blob) { skin += 1 }
      XCTAssertFalse(zone.isNamed("skin", in: blob))
    }
    XCTAssertEqual(skin, 1)
  }

  func testTemperaturesBelowZeroAreSigned() throws {
    let zones = try read(
      board([thermalZoneNode("cold", trips: [trip("low", -20_000, "passive"), trip("c", 60_000, "critical")])])
    ).get()
    XCTAssertEqual(zones[0].trips.map(\.millidegrees), [-20_000, 60_000])
  }

  func testATreeWithoutThermalZonesHasNone() throws {
    XCTAssertEqual(try read(TreeNode("", [], [TreeNode("cpus")])).get().count, 0)
    XCTAssertEqual(try read(board([])).get().count, 0)
  }

  func testAZoneThatCannotBeReadFailsTheWholeRead() {
    let good = trip("crit", 100_000, "critical")
    // A trip type the binding does not have.
    XCTAssertEqual(
      read(board([thermalZoneNode("z", trips: [trip("t", 50_000, "warm")])])).failure, .malformedZone)
    // A trip without a temperature.
    var blank = good
    blank.properties.removeAll { $0.0 == "temperature" }
    XCTAssertEqual(read(board([thermalZoneNode("z", trips: [blank])])).failure, .malformedZone)
    // A temperature below absolute zero.
    XCTAssertEqual(
      read(board([thermalZoneNode("z", trips: [trip("t", -300_000, "critical")])])).failure, .malformedZone)
    // No sensor, or a sensor list that is not one sensor.
    XCTAssertEqual(read(board([thermalZoneNode("z", sensor: [], trips: [good])])).failure, .malformedZone)
    XCTAssertEqual(
      read(board([thermalZoneNode("z", sensor: [5, 0, 6, 0], trips: [good])])).failure, .malformedZone)
    // More trips than the scratch holds.
    XCTAssertEqual(
      read(board([thermalZoneNode("z", trips: [trip("a", 1, "passive"), good])]), tripCapacity: 1).failure,
      .capacity)
    // A good zone before a bad one does not make the read succeed.
    XCTAssertEqual(
      read(board([thermalZoneNode("a", trips: [good]), thermalZoneNode("b", trips: [blank])])).failure, .malformedZone)
  }

  func testEveryTruncationIsRefused() {
    let blob = flatten(phone())
    let trips = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 8)
    defer { trips.deallocate() }
    for length in stride(from: 0, to: blob.bytes.count, by: 5) {
      let cut = TreeBlob(bytes: Array(blob.bytes[0..<length]))
      XCTAssertEqual(
        deviceTreeThermalZones(cut, trips: trips) { _, _ in }.failure, .malformedTree)
    }
  }

  /// The zones go into the kernel's thermal policy as firmware zones: the
  /// thresholds come from the trips, the freshness window from the polling
  /// period, and a hot sample on a zone from the tree raises the band.
  func testDecodedZonesDriveTheThermalPolicy() throws {
    let blob = flatten(phone())
    let tripScratch = UnsafeMutableBufferPointer<ThermalTrip>.allocate(capacity: 8)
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
    var ids: [UInt64] = []
    var windows: [UInt64] = []
    let count = try deviceTreeThermalZones(blob, trips: tripScratch) { zone, trips in
      let window = thermalFreshnessWindow(
        pollingMilliseconds: zone.pollingMilliseconds, missedPolls: 3)!
      windows.append(window)
      ids.append(
        zones.registerFirmwareZone(
          owner: 1, role: zone.isNamed("skin-thermal", in: blob) ? .skin : .platform,
          trips: trips, margins: margins, staleAfter: window))
    }.get()
    XCTAssertEqual(count, 2)
    XCTAssertFalse(ids.contains(0))
    XCTAssertEqual(zones.zone(id: ids[0])?.origin, .firmwareTable)
    XCTAssertEqual(zones.zone(id: ids[1])?.role, .skin)
    // A polled zone goes stale; an interrupt-driven one does not.
    XCTAssertLessThan(windows[0], windows[1])

    XCTAssertTrue(zones.record(owner: 1, id: ids[0], millidegrees: 40_000, now: 1))
    XCTAssertTrue(zones.record(owner: 1, id: ids[1], millidegrees: 30_000, now: 1))
    let cool = zones.evaluate(now: 2, handheld: true)
    XCTAssertTrue(cool.complete)
    XCTAssertEqual(cool.band, .nominal)
    // Past the tree's `hot` trip the zone is Serious.
    XCTAssertTrue(zones.record(owner: 1, id: ids[0], millidegrees: 95_000, now: 3))
    XCTAssertEqual(zones.evaluate(now: 4, handheld: true).band, .serious)
    // The skin zone's own trips apply to a handheld.
    XCTAssertTrue(zones.record(owner: 1, id: ids[0], millidegrees: 40_000, now: 5))
    XCTAssertTrue(zones.record(owner: 1, id: ids[1], millidegrees: 49_000, now: 5))
    XCTAssertEqual(zones.evaluate(now: 6, handheld: true).band, .critical)
  }
}
