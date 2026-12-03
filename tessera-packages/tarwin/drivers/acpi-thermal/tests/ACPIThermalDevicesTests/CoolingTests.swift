import ACPIPowerDevices
import ACPIThermalDevices
import ACPIThermalFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// A cooling device that records what it is asked.
final class Recorder: CoolingDeviceEndpoint, @unchecked Sendable {
  var requests: [CoolingRequest] = []
  var failing = false
  func information() -> Result<FanInformation, DriverError> { .failure(.unsupported("recorder")) }
  func reading() -> Result<Sampled<FanReading>, DriverError> { .failure(.unsupported("recorder")) }
  func refresh() -> Result<Sampled<FanReading>, DriverError> { .failure(.unsupported("recorder")) }
  func setCooling(_ request: CoolingRequest) -> Result<Void, DriverError> {
    guard !failing else { return .failure(.deviceNotResponding) }
    requests.append(request)
    return .success(())
  }
}

final class CoolingTests: XCTestCase {
  private func trips(_ active: [(UInt8, Int, [String])]) -> ThermalTrips {
    ThermalTrips(
      critical: nil, hot: nil, passive: nil,
      active: active.map { ThermalActiveTrip(number: $0.0, millidegrees: $0.1, devices: $0.2) })
  }

  func testADeviceIsAskedForTheHottestOfItsTripPointsReached() {
    let zone = trips([(0, 70, ["A", "B"]), (1, 60, ["A", "C"]), (2, 50, ["A"])])
    func requests(_ temperature: Int?) -> [String: CoolingRequest] {
      Dictionary(uniqueKeysWithValues: zone.cooling(at: temperature).map { ($0.device, $0.request) })
    }
    XCTAssertEqual(requests(49), ["A": .off, "B": .off, "C": .off])
    XCTAssertEqual(
      requests(50), ["A": .active(tripPoint: 2, step: 1, of: 3), "B": .off, "C": .off])
    XCTAssertEqual(
      requests(65),
      [
        "A": .active(tripPoint: 1, step: 2, of: 3), "B": .off,
        "C": .active(tripPoint: 1, step: 1, of: 1),
      ])
    XCTAssertEqual(
      requests(200),
      [
        "A": .active(tripPoint: 0, step: 3, of: 3), "B": .active(tripPoint: 0, step: 1, of: 1),
        "C": .active(tripPoint: 1, step: 1, of: 1),
      ])
    // No temperature: all of them, for all they have.
    XCTAssertEqual(requests(nil), ["A": .maximum, "B": .maximum, "C": .maximum])
    // Devices come in the order firmware first names them.
    XCTAssertEqual(zone.cooling(at: 0).map(\.device), ["A", "B", "C"])
    XCTAssertTrue(ThermalTrips.none.cooling(at: nil).isEmpty)
  }

  func testMoreCoolingIsNeverAskedForAsTheZoneCools() {
    // Firmware that numbers its trip points out of order, and names a
    // device twice in one list.
    let zone = trips([(0, 40, ["A"]), (1, 80, ["A", "A"]), (4, 60, ["A", "B"])])
    var last: [String: CoolingRequest] = [:]
    for temperature in stride(from: 100, through: 20, by: -5) {
      for assignment in zone.cooling(at: temperature) {
        if let before = last[assignment.device] {
          XCTAssertFalse(assignment.request.exceeds(before), "at \(temperature)")
        }
        last[assignment.device] = assignment.request
      }
    }
    XCTAssertEqual(last, ["A": .off, "B": .off])
    XCTAssertEqual(zone.cooling(at: 100).first?.request, .active(tripPoint: 1, step: 3, of: 3))
  }

  func testRequestsAreOrderedByHowMuchTheyAsk() {
    let half = CoolingRequest.active(tripPoint: 1, step: 1, of: 2)
    let third = CoolingRequest.active(tripPoint: 2, step: 1, of: 3)
    let all = CoolingRequest.active(tripPoint: 0, step: 2, of: 2)
    let ordered: [CoolingRequest] = [.off, third, half, all, .maximum]
    for (low, lower) in ordered.enumerated() {
      for (high, higher) in ordered.enumerated() {
        XCTAssertEqual(higher.exceeds(lower), high > low, "\(higher) over \(lower)")
      }
    }
  }

  func testTheZoneRunsTheFansOfTheMachine() async throws {
    let machine = try Machine()
    let fan0 = try await machine.fan(Desktop.fan0)
    let fan1 = try await machine.fan(Desktop.fan1)
    let fan2 = try await machine.fan(Desktop.fan2)
    machine.cooling.attach(fan: Desktop.fan0, fan0)
    machine.cooling.attach(fan: Desktop.fan1, fan1)
    machine.cooling.attach(fan: Desktop.fan2, fan2)
    let supply = try machine.manager(Desktop.fan2).supply
    _ = try await machine.zone()

    // Cool: every fan is off.
    XCTAssertEqual(try machine.settle(), [])
    XCTAssertEqual(machine[.fan0Level], 0)
    XCTAssertEqual(machine[.fan1Level], 0)
    XCTAssertEqual(supply.states.last, .off)

    // Past the lower trip point: its fans, at the state firmware names.
    machine.degrees(65)
    try machine.raise(.temperatureChanged)
    XCTAssertEqual(try machine.settle(), [])
    XCTAssertEqual(machine[.fan0Level], 40)
    XCTAssertEqual(machine[.fan1Level], 0)
    XCTAssertEqual(supply.states.last, .on)

    // Past the upper one: everything.
    machine.degrees(75)
    try machine.raise(.temperatureChanged)
    try machine.settle()
    XCTAssertEqual(machine[.fan0Level], 100)
    XCTAssertEqual(machine[.fan1Level], 100)

    // A change that asks nothing new of a fan does not set it again.
    let sets = machine[.fan0Sets]
    let powerChanges = supply.states.count
    machine.degrees(78)
    try machine.raise(.temperatureChanged)
    try machine.settle()
    XCTAssertEqual(machine[.fan0Sets], sets)
    XCTAssertEqual(supply.states.count, powerChanges)

    // Firmware moves a trip point under the temperature.
    machine[.active0] = Desktop.tenthsOfKelvin(90)
    try machine.raise(.tripPointsChanged)
    try machine.settle()
    XCTAssertEqual(machine[.fan0Level], 40)
    XCTAssertEqual(machine[.fan1Level], 0)

    // Cool again: off.
    machine.degrees(40)
    try machine.raise(.temperatureChanged)
    try machine.settle()
    XCTAssertEqual(machine[.fan0Level], 0)
    XCTAssertEqual(supply.states.last, .off)

    // Firmware stops answering: all the fans have.
    machine[.fault] = Desktop.Fault.temperatureFails.rawValue
    try machine.raise(.temperatureChanged)
    try machine.settle()
    XCTAssertEqual(machine[.fan0Level], 100)
    XCTAssertEqual(machine[.fan1Level], 100)
    XCTAssertEqual(supply.states.last, .on)
  }

  func testAFanThatAttachesLaterIsSetToWhatIsAlreadyAsked() {
    var cooling = ACPIThermalCooling()
    let request = CoolingRequest.active(tripPoint: 0, step: 1, of: 1)
    XCTAssertEqual(
      cooling.update(zone: "Z", cooling: [CoolingAssignment(device: "F", request: request)]), [])
    XCTAssertEqual(cooling.request(for: "F"), request)
    XCTAssertNil(cooling.applied(to: "F"))
    let fan = Recorder()
    XCTAssertNil(cooling.attach(fan: "F", fan))
    XCTAssertEqual(fan.requests, [request])
    XCTAssertEqual(cooling.applied(to: "F"), request)

    // A fan no zone names is left as it is.
    let other = Recorder()
    cooling.attach(fan: "G", other)
    XCTAssertTrue(other.requests.isEmpty)
    XCTAssertNil(cooling.request(for: "G"))

    // A new driver for the fan is set again: nothing says where the fan is.
    let replacement = Recorder()
    cooling.detach(fan: "F")
    XCTAssertNil(cooling.applied(to: "F"))
    cooling.attach(fan: "F", replacement)
    XCTAssertEqual(replacement.requests, [request])
  }

  func testAFanOfSeveralZonesRunsForTheOneThatNeedsItMost() {
    var cooling = ACPIThermalCooling()
    let fan = Recorder()
    cooling.attach(fan: "F", fan)
    let low = CoolingRequest.active(tripPoint: 1, step: 1, of: 2)
    let high = CoolingRequest.active(tripPoint: 0, step: 2, of: 2)
    func ask(_ zone: String, _ request: CoolingRequest) {
      cooling.update(zone: zone, cooling: [CoolingAssignment(device: "F", request: request)])
    }
    ask("A", .off)
    ask("B", low)
    XCTAssertEqual(fan.requests.last, low)
    ask("A", high)
    XCTAssertEqual(fan.requests.last, high)
    // The cooler zone cooling off changes nothing for the fan.
    let count = fan.requests.count
    ask("B", .off)
    XCTAssertEqual(fan.requests.count, count)
    ask("A", .off)
    XCTAssertEqual(fan.requests.last, .off)

    // A zone that stops naming the fan no longer asks anything of it.
    ask("A", high)
    cooling.update(zone: "A", cooling: [])
    XCTAssertEqual(fan.requests.last, .off)
    XCTAssertEqual(cooling.request(for: "F"), .off)
  }

  func testAZoneWithNobodyReadingItHasItsFansAtFullSpeed() {
    var cooling = ACPIThermalCooling()
    let fan = Recorder()
    cooling.attach(fan: "F", fan)
    cooling.update(zone: "Z", cooling: [CoolingAssignment(device: "F", request: .off)])
    XCTAssertEqual(cooling.detach(zone: "Z"), [])
    XCTAssertEqual(fan.requests.last, .maximum)
    // Its driver comes back and reads it.
    cooling.update(zone: "Z", cooling: [CoolingAssignment(device: "F", request: .off)])
    XCTAssertEqual(fan.requests.last, .off)
    // The zone itself goes: the fan is left as it is.
    let count = fan.requests.count
    XCTAssertEqual(cooling.remove(zone: "Z"), [])
    XCTAssertEqual(fan.requests.count, count)
    XCTAssertNil(cooling.request(for: "F"))
    XCTAssertEqual(cooling.detach(zone: "never there"), [])
  }

  func testAFanThatCouldNotBeSetIsTriedAgain() {
    var cooling = ACPIThermalCooling()
    let fan = Recorder()
    let other = Recorder()
    cooling.attach(fan: "F", fan)
    cooling.attach(fan: "G", other)
    let request = CoolingRequest.active(tripPoint: 0, step: 1, of: 1)
    let asked = [
      CoolingAssignment(device: "F", request: request),
      CoolingAssignment(device: "G", request: request),
    ]
    fan.failing = true
    let failures = cooling.update(zone: "Z", cooling: asked)
    XCTAssertEqual(failures.map(\.device), ["F"])
    XCTAssertEqual(failures.first?.request, request)
    XCTAssertNil(cooling.applied(to: "F"))
    // The other fan was set all the same.
    XCTAssertEqual(other.requests, [request])

    fan.failing = false
    XCTAssertEqual(cooling.update(zone: "Z", cooling: asked), [])
    XCTAssertEqual(fan.requests, [request])
    XCTAssertEqual(other.requests, [request])
  }
}
