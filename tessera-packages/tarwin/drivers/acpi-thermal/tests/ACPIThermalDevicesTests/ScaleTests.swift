import ACPIPowerDevices
import ACPIThermalDevices
import ACPIThermalFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// What each operation costs, and that it does not cost more as the
/// machine has more zones and fans. Counts are asserted; times are
/// printed.
final class ScaleTests: XCTestCase {
  private func measure(_ name: String, _ count: Int, _ body: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    let nanoseconds =
      Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
    print("benchmark \(name): \(Int(nanoseconds / Double(count))) ns each over \(count)")
  }

  func testATemperatureNotificationCostsOneEvaluationOfFirmware() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let rounds = 2000
    let before = machine.evaluations(Desktop.processor)
    try measure("temperature notification through firmware", rounds) {
      for round in 0..<rounds {
        machine.degrees(40 + round % 40)
        try machine.raise(.temperatureChanged)
      }
    }
    XCTAssertEqual(machine.evaluations(Desktop.processor), before + rounds)
    measure("zone reading", 100_000) {
      for _ in 0..<100_000 { _ = zone.reading() }
    }
    XCTAssertEqual(machine.evaluations(Desktop.processor), before + rounds)
  }

  func testSettingAFanCostsOneMethodAndOneReadBack() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    let rounds = 2000
    let before = machine.evaluations(Desktop.fan0)
    measure("fan set through firmware", rounds) {
      for round in 0..<rounds {
        _ = fan.setCooling(.active(tripPoint: UInt8(round % 2), step: 1, of: 2))
      }
    }
    XCTAssertEqual(machine.evaluations(Desktop.fan0), before + 2 * rounds)
    XCTAssertEqual(machine[.fan0Sets], UInt64(rounds))
  }

  func testAZonesChangeTouchesItsOwnFansHoweverManyOthersThereAre() {
    // Many zones of four fans each, every fan shared with the next zone.
    func build(_ zones: Int) -> (ACPIThermalCooling, [Recorder]) {
      var cooling = ACPIThermalCooling()
      let fans = (0..<zones + 3).map { _ in Recorder() }
      for (index, fan) in fans.enumerated() { cooling.attach(fan: "F\(index)", fan) }
      for zone in 0..<zones {
        cooling.update(
          zone: "Z\(zone)",
          cooling: (0..<4).map { CoolingAssignment(device: "F\(zone + $0)", request: .off) })
      }
      return (cooling, fans)
    }
    for zones in [10, 10_000] {
      var (cooling, fans) = build(zones)
      let middle = zones / 2
      let rounds = 5000
      let before = fans.reduce(0) { $0 + $1.requests.count }
      measure("zone change among \(zones) zones", rounds) {
        for round in 0..<rounds {
          let request: CoolingRequest =
            round % 2 == 0 ? .active(tripPoint: 0, step: 1, of: 1) : .off
          cooling.update(
            zone: "Z\(middle)",
            cooling: (0..<4).map { CoolingAssignment(device: "F\(middle + $0)", request: request) })
        }
      }
      // Each change sets the zone's four fans and no other.
      XCTAssertEqual(fans.reduce(0) { $0 + $1.requests.count }, before + 4 * rounds)
      for (index, fan) in fans.enumerated() where !(middle..<middle + 4).contains(index) {
        XCTAssertEqual(fan.requests.count, 1, "fan \(index)")
      }
    }
  }

  func testWhatAZoneAsksCostsItsOwnTripPoints() {
    let trips = ThermalTrips(
      critical: nil, hot: nil, passive: nil,
      active: (0..<10).map { number in
        ThermalActiveTrip(
          number: UInt8(number), millidegrees: 90_000 - number * 5000,
          devices: (0...number).map { "F\($0)" })
      })
    var asked = 0
    measure("cooling of a zone with ten trip points", 20_000) {
      for round in 0..<20_000 { asked += trips.cooling(at: 30_000 + round % 70_000).count }
    }
    XCTAssertEqual(asked, 20_000 * 10)
  }

  func testActiveRelationshipCoolingScalesWithItsTableEntries() {
    let entries = (0..<256).map { fan in
      ThermalActiveRelationship(
        fan: "F\(fan)", target: "CPU", weightPercent: 50,
        maximumLevels: [60, nil, nil, nil, nil, nil, nil, nil, nil, nil])!
    }
    let trips = ThermalTrips(
      critical: nil, hot: nil, passive: nil,
      active: [ThermalActiveTrip(number: 0, millidegrees: 50_000, devices: [])],
      activeRelationships: ThermalActiveRelationshipTable(revision: 0, entries: entries))
    var asked = 0
    let rounds = 500
    measure("relationship cooling over 256 entries", rounds) {
      for _ in 0..<rounds { asked += trips.cooling(at: 60_000).count }
    }
    XCTAssertEqual(asked, rounds * entries.count)
  }

  func testFindingTheZonesIsDoneOnceAndNotificationsAreRoutedByPath() async throws {
    let machine = try Machine()
    measure("finding the thermal zones", 2000) {
      for _ in 0..<2000 { _ = machine.platform.thermalZones }
    }
    // A thousand other drivers attached do not slow a zone's notification.
    let zone = try await machine.zone()
    for index in 0..<1000 { machine.routes.attach("\\_SB_.X\(index)") { _ in } }
    let changes = (0..<10_000).map { _ in
      PlatformChange.notified(path: Desktop.processor, value: 0x80)
    }
    let before = machine.evaluations(Desktop.processor)
    measure("routed notification", changes.count) {
      XCTAssertTrue(machine.routes.deliver(changes).isEmpty)
    }
    XCTAssertEqual(machine.evaluations(Desktop.processor), before + changes.count)
    _ = zone
  }
}
