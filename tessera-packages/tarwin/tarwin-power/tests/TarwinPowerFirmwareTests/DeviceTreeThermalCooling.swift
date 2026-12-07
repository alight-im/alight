import KCore
import TarwinPower
import TarwinPowerFirmware
import XCTest

private struct DecodedCooling {
  var tables: DeviceTreeThermalCoolingTables
  var providers: [DeviceTreeThermalCoolingProvider]
  var trips: [DeviceTreeThermalCoolingTrip]
  var maps: [DeviceTreeThermalCoolingMap]
  var references: [DeviceTreeThermalCoolingReference]
}

private func readCooling(
  _ root: TreeNode,
  providerCapacity: Int = 16, tripCapacity: Int = 32,
  mapCapacity: Int = 32, referenceCapacity: Int = 64, depthCapacity: Int = 16
) -> Result<DecodedCooling, DeviceTreeThermalCoolingFailure> {
  let blob = flatten(root)
  let providers = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>.allocate(
    capacity: providerCapacity)
  let trips = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>.allocate(capacity: tripCapacity)
  let maps = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>.allocate(capacity: mapCapacity)
  let references = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>.allocate(
    capacity: referenceCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>.allocate(
    capacity: depthCapacity)
  scratch.initialize(repeating: DeviceTreeThermalCoolingScanFrame())
  defer {
    providers.deallocate()
    trips.deallocate()
    maps.deallocate()
    references.deallocate()
    scratch.deallocate()
  }
  return deviceTreeThermalCooling(
    blob, providers: providers, trips: trips, maps: maps, references: references,
    scratchNodes: scratch
  ).map { tables in
    DecodedCooling(
      tables: tables,
      providers: Array(providers[0..<tables.providerCount]),
      trips: Array(trips[0..<tables.tripCount]),
      maps: Array(maps[0..<tables.mapCount]),
      references: Array(references[0..<tables.referenceCount]))
  }
}

private func coolingTrip(
  _ name: String, handle: UInt32? = nil, temperature: Int32 = 75_000,
  hysteresis: UInt32 = 2_000, type: String = "passive", status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("temperature", .cells([UInt32(bitPattern: temperature)])),
    ("hysteresis", .cells([hysteresis])),
    ("type", .text(type)),
  ]
  if let handle { properties.insert(("phandle", .cells([handle])), at: 0) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func coolingMap(
  _ name: String, trip: UInt32?, devices: [UInt32]?, contribution: UInt32? = nil,
  status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = []
  if let trip { properties.append(("trip", .cells([trip]))) }
  if let devices { properties.append(("cooling-device", .cells(devices))) }
  if let contribution { properties.append(("contribution", .cells([contribution]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func coolingZone(
  _ name: String, trips: [TreeNode], maps: [TreeNode], status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("thermal-sensors", .cells([30, 1]))]
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(
    name, properties,
    [
      TreeNode("trips", [], trips),
      TreeNode("cooling-maps", [], maps),
    ])
}

private func coolingProvider(
  _ name: String, handle: UInt32?, cells: UInt32, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("#cooling-cells", .cells([cells]))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func coolingBoard(
  zones: [TreeNode]? = nil,
  providersBeforeZones: Bool = false,
  providerNodes: [TreeNode]? = nil
) -> TreeNode {
  let zone = zones ?? [
    coolingZone(
      "cpu-thermal",
      trips: [
        coolingTrip("passive", handle: 9, temperature: 75_000, type: "passive"),
        coolingTrip("critical", handle: 10, temperature: 105_000, type: "critical"),
      ],
      maps: [
        coolingMap("map0", trip: 9, devices: [1, 5, 5], contribution: 55),
        coolingMap("map1", trip: 9, devices: [2, 7, 0, .max]),
      ])
  ]
  let providers = providerNodes ?? [
    coolingProvider("fan@0", handle: 2, cells: 3),
    coolingProvider("cpu@0", handle: 1, cells: 2),
  ]
  let thermal = TreeNode("thermal-zones", [], zone)
  let sensor = TreeNode("sensor@0", [("phandle", .cells([30])), ("#thermal-sensor-cells", .cells([1]))])
  return TreeNode(
    "", [],
    providersBeforeZones ? providers + [thermal, sensor] : [thermal, sensor] + providers)
}

final class DeviceTreeThermalCoolingTests: XCTestCase {
  func testCoolingEvidenceDecodesProvidersTripsMapsAndExactReferences() throws {
    let decoded = try readCooling(coolingBoard()).get()
    XCTAssertEqual(
      decoded.tables,
      DeviceTreeThermalCoolingTables(providerCount: 2, tripCount: 2, mapCount: 2, referenceCount: 2))

    // Provider output is sorted by phandle, not by the tree's reverse order.
    XCTAssertEqual(decoded.providers.map(\.handle), [1, 2])
    XCTAssertEqual(decoded.providers.map(\.specifierCells), [2, 3])
    XCTAssertTrue(decoded.providers[0].isNamed("cpu@0", in: flatten(coolingBoard())))
    XCTAssertTrue(decoded.providers[1].isNamed("fan@0", in: flatten(coolingBoard())))

    XCTAssertEqual(decoded.trips.map(\.handle), [9, 10])
    XCTAssertEqual(decoded.trips[0].temperatureMillidegrees, 75_000)
    XCTAssertEqual(decoded.trips[0].hysteresisMillidegrees, 2_000)
    XCTAssertEqual(decoded.trips[0].kind, .passive)
    XCTAssertEqual(decoded.trips[1].kind, .critical)

    XCTAssertEqual(decoded.maps.count, 2)
    XCTAssertEqual(decoded.maps[0].tripIndex, 0)
    XCTAssertEqual(decoded.maps[0].contribution, 55)
    XCTAssertEqual(decoded.maps[0].deviceStart, 0)
    XCTAssertEqual(decoded.maps[0].deviceCount, 1)
    XCTAssertNil(decoded.maps[1].contribution)
    XCTAssertEqual(decoded.maps[1].deviceStart, 1)
    XCTAssertEqual(decoded.maps[1].deviceCount, 1)

    let passive = decoded.references[0]
    XCTAssertEqual(passive.providerHandle, 1)
    XCTAssertEqual(passive.providerIndex, 0)
    XCTAssertNil(passive.thermalMitigationDevice)
    XCTAssertEqual(passive.minimumState, 5)
    XCTAssertEqual(passive.maximumState, 5)
    let fan = decoded.references[1]
    XCTAssertEqual(fan.providerHandle, 2)
    XCTAssertEqual(fan.providerIndex, 1)
    XCTAssertEqual(fan.thermalMitigationDevice, 7)
    XCTAssertEqual(fan.minimumState, 0)
    XCTAssertEqual(fan.maximumState, .max)
  }

  func testReferencesResolveForwardProvidersAndPreserveImmutableSpecifierBytes() throws {
    let root = coolingBoard(providersBeforeZones: false)
    let blob = flatten(root)
    let decoded = try readCooling(root).get()
    let fan = decoded.references[1]
    XCTAssertEqual(fan.specifierCell(blob, at: 0), 7)
    XCTAssertEqual(fan.specifierCell(blob, at: 1), 0)
    XCTAssertEqual(fan.specifierCell(blob, at: 2), .max)
    XCTAssertNil(fan.specifierCell(blob, at: 3))

    // Move the providers before the thermal zones as well: either input order
    // resolves because provider collection is complete before map validation.
    let forward = coolingBoard(providersBeforeZones: true)
    XCTAssertEqual(try readCooling(forward).get().tables.referenceCount, 2)
  }

  func testNoThermalZonesIsAValidEmptyRead() throws {
    let decoded = try readCooling(TreeNode("", [], [coolingProvider("cpu@0", handle: 1, cells: 2)])).get()
    XCTAssertEqual(decoded.tables.providerCount, 1)
    XCTAssertEqual(decoded.tables.tripCount, 0)
    XCTAssertEqual(decoded.tables.mapCount, 0)
    XCTAssertEqual(decoded.tables.referenceCount, 0)
  }

  func testDisabledZonesTripsMapsAndUnreferencedProvidersProduceNoAssociations() throws {
    let disabledZone = coolingZone(
      "disabled-thermal",
      trips: [coolingTrip("bad", handle: 20, temperature: -300_000, type: "not-a-kind")],
      maps: [coolingMap("bad", trip: 20, devices: [99])], status: "disabled")
    let active = coolingZone(
      "cpu-thermal",
      trips: [
        coolingTrip("off", handle: 11, status: "disabled"),
        coolingTrip("on", handle: 12, temperature: 80_000),
      ],
      maps: [
        coolingMap("off", trip: 12, devices: [1, 0, 2], status: "disabled"),
        coolingMap("on", trip: 12, devices: [1, 0, 2]),
      ])
    let decoded = try readCooling(coolingBoard(zones: [disabledZone, active])).get()
    XCTAssertEqual(decoded.tables.tripCount, 1)
    XCTAssertEqual(decoded.trips[0].handle, 12)
    XCTAssertEqual(decoded.tables.mapCount, 1)
    XCTAssertTrue(decoded.maps[0].isNamed("on", in: flatten(coolingBoard(zones: [disabledZone, active]))))
  }

  func testMalformedCoolingTopologyIsRefused() {
    let goodTrip = coolingTrip("passive", handle: 9)
    func zoneWithMap(_ map: TreeNode, trip: TreeNode? = nil) -> TreeNode {
      coolingZone("cpu-thermal", trips: [trip ?? goodTrip], maps: [map])
    }

    // A map must name exactly one same-zone trip and one cooling-device list.
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [zoneWithMap(coolingMap("missing", trip: nil, devices: [1, 0, 1]))]))
        .failure,
      .malformedMap)
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [zoneWithMap(coolingMap("missing", trip: 9, devices: nil))])).failure,
      .malformedMap)

    // Cross-zone trip references do not become cooling policy.
    let other = coolingZone(
      "other-thermal", trips: [coolingTrip("other", handle: 44)], maps: [])
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [zoneWithMap(coolingMap("cross", trip: 44, devices: [1, 0, 1])), other]))
        .failure,
      .malformedMap)

    // Unknown, disabled and inverted concrete cooling states are malformed.
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [zoneWithMap(coolingMap("unknown", trip: 9, devices: [99, 0, 1]))]))
        .failure,
      .malformedReference)
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [zoneWithMap(coolingMap("inverted", trip: 9, devices: [1, 4, 3]))]))
        .failure,
      .malformedReference)
    let disabledProvider = coolingProvider("cpu@0", handle: 1, cells: 2, status: "disabled")
    XCTAssertEqual(
      readCooling(coolingBoard(providerNodes: [disabledProvider])).failure,
      .malformedReference)
  }

  func testMalformedProviderAndTripEvidenceIsRefused() {
    XCTAssertEqual(
      readCooling(coolingBoard(providerNodes: [coolingProvider("bad@0", handle: 1, cells: 1)])).failure,
      .malformedProvider)
    XCTAssertEqual(
      readCooling(coolingBoard(providerNodes: [coolingProvider("bad@0", handle: 1, cells: 4)])).failure,
      .malformedProvider)

    var noTemperature = coolingTrip("bad", handle: 9)
    noTemperature.properties.removeAll { $0.0 == "temperature" }
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [coolingZone("z", trips: [noTemperature], maps: [])])).failure,
      .malformedTrip)

    var badType = coolingTrip("bad", handle: 9, type: "warm")
    badType.properties.append(("type", .text("passive")))
    XCTAssertEqual(
      readCooling(coolingBoard(zones: [coolingZone("z", trips: [badType], maps: [])])).failure,
      .malformedTrip)
  }

  func testFixedOutputCapacityIsExact() {
    let root = coolingBoard()
    XCTAssertEqual(readCooling(root, providerCapacity: 1).failure, .capacity)
    XCTAssertEqual(readCooling(root, tripCapacity: 1).failure, .capacity)
    XCTAssertEqual(readCooling(root, mapCapacity: 1).failure, .capacity)
    XCTAssertEqual(readCooling(root, referenceCapacity: 1).failure, .capacity)
    XCTAssertEqual(readCooling(root, depthCapacity: 4).failure, .capacity)
  }

  func testMalformedMapLeavesMapAndReferenceOutputUnwritten() throws {
    let root = coolingBoard(zones: [
      coolingZone(
        "cpu-thermal",
        trips: [coolingTrip("passive", handle: 9)],
        maps: [
          coolingMap("good", trip: 9, devices: [1, 0, 1]),
          coolingMap("bad", trip: 77, devices: [1, 0, 1]),
        ])
    ])
    let blob = flatten(root)
    let providers = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>.allocate(capacity: 4)
    let trips = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>.allocate(capacity: 4)
    let maps = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>.allocate(capacity: 4)
    let references = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>.allocate(capacity: 4)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>.allocate(capacity: 8)
    scratch.initialize(repeating: DeviceTreeThermalCoolingScanFrame())
    defer {
      providers.deallocate()
      trips.deallocate()
      maps.deallocate()
      references.deallocate()
      scratch.deallocate()
    }
    let untouched = DeviceTreeThermalCoolingMap(
      zoneNameOffset: 1, zoneNameLength: 2, mapNameOffset: 3, mapNameLength: 4,
      tripIndex: 99, contribution: 88, deviceStart: 77, deviceCount: 66)
    maps.initializeElement(at: 0, to: untouched)
    XCTAssertEqual(
      deviceTreeThermalCooling(
        blob, providers: providers, trips: trips, maps: maps, references: references,
        scratchNodes: scratch).failure,
      .malformedMap)
    XCTAssertEqual(maps[0], untouched)
  }

  func testEveryTruncationIsRefused() {
    let blob = flatten(coolingBoard())
    let providers = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>.allocate(capacity: 4)
    let trips = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>.allocate(capacity: 4)
    let maps = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>.allocate(capacity: 4)
    let references = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>.allocate(capacity: 4)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>.allocate(capacity: 8)
    scratch.initialize(repeating: DeviceTreeThermalCoolingScanFrame())
    defer {
      providers.deallocate()
      trips.deallocate()
      maps.deallocate()
      references.deallocate()
      scratch.deallocate()
    }
    for length in stride(from: 0, to: blob.bytes.count, by: 17) {
      let cut = TreeBlob(bytes: Array(blob.bytes[0..<length]))
      XCTAssertEqual(
        deviceTreeThermalCooling(
          cut, providers: providers, trips: trips, maps: maps, references: references,
          scratchNodes: scratch).failure,
        .malformedTree)
    }
  }

  /// Decode cost is a constant number of tree passes plus logarithmic endpoint
  /// lookup, so per-map cost must stay level as the number of independent
  /// zones, trips, maps and references grows.
  func testDecodeScalesWithCoolingMapsNotWithMachineSizeSquared() throws {
    func tree(_ count: Int) -> TreeNode {
      var zones: [TreeNode] = []
      zones.reserveCapacity(count)
      for index in 0..<count {
        let handle = UInt32(100 + index)
        zones.append(
          coolingZone(
            "z\(index)-thermal",
            trips: [coolingTrip("passive", handle: handle, temperature: 70_000)],
            maps: [coolingMap("map", trip: handle, devices: [1, 0, 3], contribution: 1)]))
      }
      return coolingBoard(zones: zones)
    }

    func nanosecondsPerMap(_ count: Int) throws -> Double {
      let root = tree(count)
      let blob = flatten(root)
      let providers = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingProvider>.allocate(capacity: 2)
      let trips = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingTrip>.allocate(capacity: count)
      let maps = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingMap>.allocate(capacity: count)
      let references = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingReference>.allocate(capacity: count)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeThermalCoolingScanFrame>.allocate(capacity: 8)
      scratch.initialize(repeating: DeviceTreeThermalCoolingScanFrame())
      defer {
        providers.deallocate()
        trips.deallocate()
        maps.deallocate()
        references.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try deviceTreeThermalCooling(
          blob, providers: providers, trips: trips, maps: maps, references: references,
          scratchNodes: scratch
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.mapCount, count)
        XCTAssertEqual(tables.referenceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }

    let small = try nanosecondsPerMap(64)
    let large = try nanosecondsPerMap(4_096)
    print("devicetree thermal cooling: \(small) ns/map at 64, \(large) ns/map at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
