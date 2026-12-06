import ACPIPowerDevices
import ACPIThermalDevices
import ACPIThermalFirmware
import TarwinDeviceKit
import XCTest

final class RelationshipTests: XCTestCase {
  private func relationshipObject(
    fan: String = "\\_SB_.FAN0", target: String = "\\_SB_.CPU0",
    ac0: UInt64 = 90, ac1: UInt64 = 55
  ) -> ACPIObject {
    var levels: [ACPIObject] = []
    for index in 0..<10 {
      let value: UInt64
      if index == 0 { value = ac0 } else if index == 1 { value = ac1 } else { value = 0xffff_ffff }
      levels.append(.integer(value))
    }
    return .package(
      [.reference(fan), .reference(target), .integer(70)] + levels)
  }

  private func firmware(includePolicy: Bool = true) -> [String: Result<ACPIObject, DriverError>] {
    var objects: [String: Result<ACPIObject, DriverError>] = [
      "_TMP": .success(.integer(3300)),
      "_CRT": .success(.integer(4000)),
      "_HOT": .success(.integer(3900)),
      "_CR3": .success(.integer(3600)),
      "_PSV": .success(.integer(3500)),
      "_PSL": .success(.package([.reference("\\_SB_.CPU0"), .reference("\\_SB_.CPU1")])),
      "_TC1": .success(.integer(2)),
      "_TC2": .success(.integer(3)),
      "_TFP": .success(.integer(250)),
      "_TSP": .success(.integer(10)),
      "_MTL": .success(.integer(20)),
      "_AC0": .success(.integer(3400)),
      "_AC1": .success(.integer(3200)),
      // Malformed enough to prove `_ART` prevents it being evaluated.
      "_AL0": .success(.integer(1)),
      "_ART": .success(.package([.integer(0), relationshipObject()])),
      "_TZD": .success(.package([.reference("\\_SB_.CPU0"), .reference("\\_SB_.GPU0")])),
      "_TSN": .success(.reference("\\_SB_.TMP0")),
      "_TRT": .success(
        .package([
          .package([
            .reference("\\_SB_.SOC"), .reference("\\_SB_.CPU0"),
            .integer(2), .integer(12), .integer(0), .integer(0), .integer(0), .integer(0),
          ])
        ])),
    ]
    if includePolicy { objects["_SCP"] = .success(.none) }
    return objects
  }

  private func zone(
    _ objects: [String: Result<ACPIObject, DriverError>]
  ) async throws -> (ACPIThermalZoneDriver, Scripted) {
    let machine = try Machine()
    let manager = try machine.manager(Desktop.processor)
    let scripted = Scripted(objects)
    machine.environment.methods[manager.handle] = scripted
    let driver = ACPIThermalZoneDriver(environment: machine.environment)
    try await driver.start(context: manager.context, restart: nil).get()
    return (driver, scripted)
  }

  func testAZoneKeepsPassiveAndRelationshipEvidenceExactly() async throws {
    let (zone, _) = try await zone(firmware())
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.millidegrees, 56_850)
    XCTAssertEqual(reading.trips.critical, 126_850)
    XCTAssertEqual(reading.trips.hot, 116_850)
    XCTAssertEqual(reading.trips.warm, 86_850)
    XCTAssertEqual(reading.trips.passive, 76_850)
    XCTAssertFalse(reading.warm)
    XCTAssertEqual(
      reading.trips.passiveCooling,
      ThermalPassiveCooling(
        processors: ["\\_SB_.CPU0", "\\_SB_.CPU1"], thermalConstant1: 2,
        thermalConstant2: 3, fastSamplingMilliseconds: 250,
        samplingTenthsOfSecond: 10, minimumThrottlePercent: 20))
    XCTAssertEqual(reading.trips.passiveCooling.effectiveSamplingMilliseconds, 250)

    let art = try XCTUnwrap(reading.trips.activeRelationships)
    XCTAssertEqual(art.revision, 0)
    XCTAssertEqual(art.entries.count, 1)
    XCTAssertEqual(art.entries[0].fan, "\\_SB_.FAN0")
    XCTAssertEqual(art.entries[0].target, "\\_SB_.CPU0")
    XCTAssertEqual(art.entries[0].weightPercent, 70)
    XCTAssertEqual(art.entries[0].maximumLevels[0], 90)
    XCTAssertEqual(art.entries[0].maximumLevels[1], 55)
    XCTAssertNil(art.entries[0].maximumLevels[2])
    // `_ALx` is intentionally absent when `_ART` is authoritative.
    XCTAssertEqual(reading.trips.active.map(\.devices), [[], []])

    XCTAssertEqual(reading.trips.thermalRelationships.count, 1)
    XCTAssertEqual(reading.trips.thermalRelationships[0].source, "\\_SB_.SOC")
    XCTAssertEqual(reading.trips.thermalRelationships[0].target, "\\_SB_.CPU0")
    XCTAssertEqual(reading.trips.thermalRelationships[0].influenceTenthsKelvinPerWatt, 2)
    XCTAssertEqual(reading.trips.thermalRelationships[0].samplingTenthsOfSecond, 12)
    XCTAssertEqual(reading.trips.zoneDevices, ["\\_SB_.CPU0", "\\_SB_.GPU0"])
    XCTAssertEqual(reading.trips.sensorDevice, "\\_SB_.TMP0")
    XCTAssertEqual(
      reading.cooling,
      [CoolingAssignment(device: "\\_SB_.FAN0", request: .activeLimited(tripPoint: 1, percentLimit: 55))])
  }

  func testActiveRelationshipCoolingChoosesTheStrongestReachedLimit() {
    let entry = ThermalActiveRelationship(
      fan: "FAN", target: "CPU", weightPercent: 80,
      maximumLevels: [90, 55, nil, nil, nil, nil, nil, nil, nil, nil])!
    let secondTarget = ThermalActiveRelationship(
      fan: "FAN", target: "GPU", weightPercent: 20,
      maximumLevels: [95, nil, nil, nil, nil, nil, nil, nil, nil, nil])!
    let trips = ThermalTrips(
      critical: nil, hot: nil, passive: nil,
      active: [
        ThermalActiveTrip(number: 0, millidegrees: 80_000, devices: ["WRONG"]),
        ThermalActiveTrip(number: 1, millidegrees: 60_000, devices: ["WRONG"]),
      ],
      activeRelationships: ThermalActiveRelationshipTable(
        revision: 0, entries: [entry, secondTarget]))
    XCTAssertEqual(
      trips.cooling(at: 59_999),
      [CoolingAssignment(device: "FAN", request: .off)])
    XCTAssertEqual(
      trips.cooling(at: 60_000),
      [CoolingAssignment(device: "FAN", request: .activeLimited(tripPoint: 1, percentLimit: 55))])
    XCTAssertEqual(
      trips.cooling(at: 80_000),
      [CoolingAssignment(device: "FAN", request: .activeLimited(tripPoint: 0, percentLimit: 95))])
    XCTAssertEqual(
      trips.cooling(at: nil),
      [CoolingAssignment(device: "FAN", request: .maximum)])
    let neverEngaged = ThermalActiveRelationship(
      fan: "FAN", target: "CPU", weightPercent: 100,
      maximumLevels: [nil, 0, nil, nil, nil, nil, nil, nil, nil, nil])!
    let offTrips = ThermalTrips(
      critical: nil, hot: nil, passive: nil, active: trips.active,
      activeRelationships: ThermalActiveRelationshipTable(revision: 0, entries: [neverEngaged]))
    XCTAssertEqual(
      offTrips.cooling(at: 60_000),
      [CoolingAssignment(device: "FAN", request: .off)])
  }

  func testCoolingPolicyWritesArgumentsAndRereadsTheZone() async throws {
    let (zone, scripted) = try await zone(firmware())
    let before = try XCTUnwrap(zone.reading().get().reading.trips.active.first?.millidegrees)
    XCTAssertEqual(before, 66_850)
    scripted.objects["_AC0"] = .success(.integer(3200))
    scripted.objects["_TSP"] = .success(.integer(7))
    scripted.objects["_TFP"] = nil
    let policy = try XCTUnwrap(ThermalCoolingPolicy(mode: .passive, acousticLimit: 4, powerLimit: 2))
    try zone.setCoolingPolicy(policy).get()
    XCTAssertEqual(scripted.last("_SCP"), [1, 4, 2])
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.trips.active.first?.millidegrees, 46_850)
    XCTAssertNil(reading.trips.passiveCooling.fastSamplingMilliseconds)
    XCTAssertEqual(reading.trips.passiveCooling.effectiveSamplingMilliseconds, 700)
  }

  func testRelationshipChangeNotificationRereadsBothTables() async throws {
    let (zone, scripted) = try await zone(firmware())
    XCTAssertEqual(
      try zone.reading().get().reading.trips.activeRelationships?.entries[0].target,
      "\\_SB_.CPU0")
    scripted.objects["_ART"] = .success(
      .package([.integer(0), relationshipObject(target: "\\_SB_.GPU0")]))
    scripted.objects["_TRT"] = .success(
      .package([
        .package([
          .reference("\\_SB_.WIFI"), .reference("\\_SB_.GPU0"),
          .integer(4), .integer(20), .integer(1), .integer(2), .integer(3), .integer(4),
        ])
      ]))
    zone.notified(0x83)
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.trips.activeRelationships?.entries[0].target, "\\_SB_.GPU0")
    XCTAssertEqual(reading.trips.thermalRelationships[0].source, "\\_SB_.WIFI")
    XCTAssertEqual(reading.trips.thermalRelationships[0].reserved4, 4)
  }

  func testCoolingPolicyRequiresFirmwareSupportAndValidScale() async throws {
    let (zone, _) = try await zone(firmware(includePolicy: false))
    let policy = try XCTUnwrap(ThermalCoolingPolicy(mode: .active, acousticLimit: 1, powerLimit: 5))
    refused(zone.setCoolingPolicy(policy))
    XCTAssertNil(ThermalCoolingPolicy(mode: .active, acousticLimit: 0, powerLimit: 5))
    XCTAssertNil(ThermalCoolingPolicy(mode: .active, acousticLimit: 1, powerLimit: 6))
  }

  func testMalformedRelationshipTablesRefuseTheZone() async throws {
    var objects = firmware()
    for broken in [
      ACPIObject.package([]),
      .package([.integer(1), relationshipObject()]),
      .package([.integer(0), .package([.reference("FAN")])]),
      .package([
        .integer(0),
        relationshipObject(ac0: 101),
      ]),
    ] {
      objects["_ART"] = .success(broken)
      let machine = try Machine()
      let manager = try machine.manager(Desktop.processor)
      machine.environment.methods[manager.handle] = Scripted(objects)
      let driver = ACPIThermalZoneDriver(environment: machine.environment)
      try await driver.start(context: manager.context, restart: nil).get()
      XCTAssertNil(try driver.reading().get().reading.millidegrees)
      refused(driver.refresh())
    }
  }

  func testMalformedThermalRelationshipsRefuseTheZone() async throws {
    var objects = firmware()
    objects["_TRT"] = .success(
      .package([
        .package([
          .reference("SOURCE"), .reference("TARGET"), .integer(1), .integer(1),
          .integer(0), .integer(0), .integer(0),
        ])
      ]))
    let machine = try Machine()
    let manager = try machine.manager(Desktop.processor)
    machine.environment.methods[manager.handle] = Scripted(objects)
    let driver = ACPIThermalZoneDriver(environment: machine.environment)
    try await driver.start(context: manager.context, restart: nil).get()
    XCTAssertNil(try driver.reading().get().reading.millidegrees)
    refused(driver.refresh())
  }

  func testMinimumThrottleOutsidePercentageRefusesTheZone() async throws {
    var objects = firmware()
    objects["_MTL"] = .success(.integer(101))
    let machine = try Machine()
    let manager = try machine.manager(Desktop.processor)
    machine.environment.methods[manager.handle] = Scripted(objects)
    let driver = ACPIThermalZoneDriver(environment: machine.environment)
    try await driver.start(context: manager.context, restart: nil).get()
    XCTAssertNil(try driver.reading().get().reading.millidegrees)
    refused(driver.refresh())
  }

  func testLegacyPassiveSamplingConvertsExactly() {
    let passive = ThermalPassiveCooling(
      processors: [], thermalConstant1: nil, thermalConstant2: nil,
      fastSamplingMilliseconds: nil, samplingTenthsOfSecond: 12)
    XCTAssertEqual(passive.effectiveSamplingMilliseconds, 1200)
    let both = ThermalPassiveCooling(
      processors: [], thermalConstant1: nil, thermalConstant2: nil,
      fastSamplingMilliseconds: 4, samplingTenthsOfSecond: 12)
    XCTAssertEqual(both.effectiveSamplingMilliseconds, 4)
  }
}
