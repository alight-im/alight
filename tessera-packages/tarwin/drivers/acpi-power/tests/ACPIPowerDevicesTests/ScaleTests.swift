import ACPIPowerDevices
import ACPIPowerFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// What an operation costs, and that it does not grow with how long the
/// machine has run or how many devices it has.
final class ScaleTests: XCTestCase {
  private func seconds(_ body: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    let elapsed = try clock.measure(body)
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }

  /// A status notification runs the same firmware methods the first time
  /// and the hundred-thousandth, and none while nothing is notified.
  func testAStatusNotificationCostsTheSameFirmwareWorkForever() async throws {
    let machine = try Machine()
    let driver = try await machine.battery()
    let battery = try XCTUnwrap(driver.unit)
    try battery.setAlert(atPercent: 10).get()

    func cost(_ rounds: Int) throws -> (evaluations: Int, seconds: Double) {
      let before = machine.evaluations(Laptop.battery)
      let time = try seconds {
        for round in 0..<rounds {
          machine[.remaining] = UInt64(1000 + round % 40000)
          try machine.raise(.batteryStatus)
        }
      }
      return (machine.evaluations(Laptop.battery) - before, time)
    }
    let first = try cost(1)
    let many = try cost(20_000)
    XCTAssertEqual(many.evaluations, first.evaluations * 20_000)
    // Reading what the driver holds runs no firmware at all.
    let held = machine.evaluations(Laptop.battery)
    let reads = seconds {
      for _ in 0..<200_000 { _ = battery.reading() }
    }
    XCTAssertEqual(machine.evaluations(Laptop.battery), held)
    print(
      "acpi-power: status notification \(many.seconds / 20_000 * 1e6) us each over 20000,",
      "\(first.evaluations) method evaluations each; held reading",
      "\(reads / 200_000 * 1e9) ns each")
  }

  /// A notification reaches the driver of the device it names and no
  /// other, however many drivers are attached: only the devices named run
  /// firmware. The times are printed, not asserted, since the machine the
  /// tests share decides them.
  func testANotificationFindsItsDriverAmongThousands() async throws {
    func route(_ count: Int) async throws -> Double {
      let environment = Environment()
      var routes = ACPINotificationRoutes()
      var units: [ACPILid] = []
      var firmware: [Scripted] = []
      for index in 0..<count {
        let manager = Manager(id: UInt64(index + 1), properties: ["acpi.hid": .string("PNP0C0D")])
        let scripted = Scripted(["_LID": .success(.integer(1))])
        environment.methods[manager.slotHandle] = scripted
        let driver = ACPILidDriver(environment: environment)
        try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
        routes.attach("\\_SB_.L\(index)", driver)
        units.append(try XCTUnwrap(driver.unit))
        firmware.append(scripted)
      }
      for scripted in firmware { scripted.calls = [] }
      let rounds = 50_000
      let changes = (0..<64).map {
        PlatformChange.notified(path: "\\_SB_.L\(($0 * 7919) % count)", value: 0x80)
      }
      let time = seconds {
        for round in 0..<rounds {
          let change = changes[round % changes.count]
          XCTAssertTrue(routes.deliver([change]).isEmpty)
        }
      }
      // Only the devices named were read, once per notification.
      XCTAssertEqual(firmware.reduce(0) { $0 + $1.calls.count }, rounds)
      let named = Set(changes.map { change -> String in
        if case .notified(let path, _) = change { return path }
        return ""
      })
      XCTAssertEqual(firmware.filter { !$0.calls.isEmpty }.count, named.count)
      return time / Double(rounds)
    }
    let few = try await route(16)
    let many = try await route(4096)
    print("acpi-power: routed notification \(few * 1e9) ns among 16, \(many * 1e9) ns among 4096")
  }

  func testTheSummaryOfManyBatteriesIsOnePassOverThem() throws {
    func reading(_ index: Int) throws -> BatteryReading {
      BatteryReading(
        information: try BatteryInformation(basic: [
          .integer(0), .integer(50000), .integer(40000), .integer(1), .integer(11100),
          .integer(100), .integer(50), .integer(1), .integer(1), .text([]), .text([]),
          .text([]), .text([]),
        ]),
        status: try BatteryStatus([
          .integer(1), .integer(5000), .integer(UInt64(20000 + index % 20000)), .integer(12000),
        ]))
    }
    func cost(_ count: Int) throws -> Double {
      let batteries = try (0..<count).map(reading)
      let rounds = 400_000 / count
      var percent: UInt32 = 0
      let time = seconds {
        for _ in 0..<rounds {
          percent &+= PowerSupplySummary(batteries: batteries, chargers: []).batteryPercent ?? 0
        }
      }
      XCTAssertGreaterThan(percent, 0)
      return time / Double(rounds * count)
    }
    let few = try cost(4)
    let many = try cost(4096)
    print("acpi-power: summary \(few * 1e9) ns per battery of 4, \(many * 1e9) ns per battery of 4096")
  }
}
