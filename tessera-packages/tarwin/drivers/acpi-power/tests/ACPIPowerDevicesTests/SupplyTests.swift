import ACPIPowerDevices
import TarwinDeviceKit
import XCTest

/// Decoding of what firmware returns, and the figures the power service
/// publishes from several sources.
final class SupplyTests: XCTestCase {
  private func information(full: UInt64, design: UInt64 = 50000, unit: UInt64 = 0) throws
    -> BatteryInformation
  {
    try BatteryInformation(basic: [
      .integer(unit), .integer(design), .integer(full), .integer(1), .integer(11100),
      .integer(100), .integer(50), .integer(1), .integer(1), .text([]), .text([]), .text([]),
      .text([]),
    ])
  }

  private func reading(
    state: UInt64, rate: UInt64, remaining: UInt64, full: UInt64 = 40000
  ) throws -> BatteryReading {
    BatteryReading(
      information: try information(full: full),
      status: try BatteryStatus([
        .integer(state), .integer(rate), .integer(remaining), .integer(12000),
      ]))
  }

  func testTwoBatteriesCountByWhatTheyHold() throws {
    // A large battery nearly empty and a small one full.
    let large = try reading(state: 1, rate: 10000, remaining: 8000, full: 80000)
    let small = try reading(state: 0, rate: 0, remaining: 20000, full: 20000)
    let summary = PowerSupplySummary(
      batteries: [large, small], chargers: [ChargerReading(online: false)])
    XCTAssertEqual(summary.batteryPercent, 28)
    XCTAssertEqual(summary.state, .discharging)
    XCTAssertEqual(summary.externalPower, false)
    XCTAssertEqual(summary.drawMilliwatts, 10000)
    XCTAssertEqual(summary.secondsToEmpty, large.secondsToEmpty)
    XCTAssertNil(summary.secondsToFull)
    XCTAssertFalse(summary.critical)
  }

  func testTheStateOfTheMachineIsTheStateOfItsBusiestBattery() throws {
    let charging = try reading(state: 2, rate: 20000, remaining: 20000)
    let full = try reading(state: 0, rate: 0, remaining: 40000)
    let held = try reading(state: 0, rate: 0, remaining: 30000)
    let online = [ChargerReading(online: true)]

    var summary = PowerSupplySummary(batteries: [full, charging], chargers: online)
    XCTAssertEqual(summary.state, .charging)
    XCTAssertEqual(summary.secondsToFull, charging.secondsToFull)
    XCTAssertEqual(summary.drawMilliwatts, 0)
    XCTAssertEqual(summary.externalPower, true)

    summary = PowerSupplySummary(batteries: [full, full], chargers: online)
    XCTAssertEqual(summary.state, .full)
    XCTAssertEqual(summary.batteryPercent, 100)

    summary = PowerSupplySummary(batteries: [full, held], chargers: online)
    XCTAssertEqual(summary.state, .notCharging)

    let critical = try reading(state: 5, rate: 5000, remaining: 500)
    summary = PowerSupplySummary(batteries: [full, critical], chargers: [])
    XCTAssertTrue(summary.critical)
    XCTAssertEqual(summary.state, .discharging)
    XCTAssertNil(summary.externalPower)
  }

  func testAMachineWithoutBatteriesOrWithEmptyBays() throws {
    var summary = PowerSupplySummary(batteries: [], chargers: [ChargerReading(online: true)])
    XCTAssertNil(summary.batteryPercent)
    XCTAssertEqual(summary.state, .unknown)
    XCTAssertEqual(summary.externalPower, true)
    XCTAssertNil(summary.secondsToEmpty)

    let present = try reading(state: 1, rate: 8000, remaining: 10000)
    summary = PowerSupplySummary(batteries: [.absent, present], chargers: [])
    XCTAssertEqual(summary.batteryPercent, 25)

    // Two adapters, one of which firmware cannot read: the one that is
    // connected decides; with none connected nothing is known.
    summary = PowerSupplySummary(
      batteries: [], chargers: [ChargerReading(online: nil), ChargerReading(online: true)])
    XCTAssertEqual(summary.externalPower, true)
    summary = PowerSupplySummary(
      batteries: [], chargers: [ChargerReading(online: nil), ChargerReading(online: false)])
    XCTAssertNil(summary.externalPower)

    // No adapter is described, and a battery is being charged.
    let charging = try reading(state: 2, rate: 1000, remaining: 100)
    summary = PowerSupplySummary(batteries: [charging], chargers: [])
    XCTAssertEqual(summary.externalPower, true)
  }

  func testPackagesOfTheWrongShapeAreRefused() throws {
    let good: [ACPIObject] = [.integer(1), .integer(100), .integer(200), .integer(12000)]
    XCTAssertNoThrow(try BatteryStatus(good))
    XCTAssertThrowsError(try BatteryStatus(Array(good.dropLast())))
    for index in good.indices {
      var bad = good
      bad[index] = .text([0x31])
      XCTAssertThrowsError(try BatteryStatus(bad))
      bad[index] = .package([])
      XCTAssertThrowsError(try BatteryStatus(bad))
    }
    XCTAssertThrowsError(try BatteryInformation(basic: []))
    XCTAssertThrowsError(try BatteryInformation(extended: Array(repeating: .integer(0), count: 19)))
    // A power unit that is neither.
    XCTAssertThrowsError(try information(full: 100, unit: 2))
  }

  func testLabelsFromFirmwareAreBoundedText() throws {
    func labelled(_ object: ACPIObject) throws -> String {
      try BatteryInformation(basic: [
        .integer(0), .integer(1), .integer(1), .integer(1), .integer(1), .integer(1),
        .integer(1), .integer(1), .integer(1), object, .text([]), .text([]), .text([]),
      ]).model
    }
    XCTAssertEqual(try labelled(.text(Array("  AB12 ".utf8))), "AB12")
    // Some firmware returns a buffer, terminated and followed by junk.
    XCTAssertEqual(try labelled(.buffer([0x41, 0x42, 0, 0x43])), "AB")
    // An integer where the name should be is no name.
    XCTAssertEqual(try labelled(.integer(7)), "")
    let long = try labelled(.text(Array(repeating: 0x5a, count: 5000)))
    XCTAssertLessThan(long.utf8.count, 5000)
    XCTAssertFalse(long.isEmpty)
    // Bytes that are not text never make text that is not text.
    let odd = try labelled(.text([0xff, 0x07, 0x41, 0x1b]))
    XCTAssertTrue(odd.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7f })
    XCTAssertTrue(odd.contains("A"))
  }

  /// Whatever firmware returns, a reading is refused or is within what a
  /// reading can be.
  func testAnyFirmwareAnswerDecodesToSomethingSaneOrIsRefused() async throws {
    var generator = SystemRandomNumberGenerator()
    func object(_ depth: Int) -> ACPIObject {
      let edge: [UInt64] = [0, 1, 2, 3, 100, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, .max]
      switch Int.random(in: 0..<(depth > 0 ? 12 : 10), using: &generator) {
      case 0..<3: return .integer(UInt64.random(in: 0...3, using: &generator))
      case 3..<6: return .integer(UInt64.random(in: 0...200_000, using: &generator))
      case 6: return .integer(edge.randomElement(using: &generator)!)
      case 7:
        return .text(
          (0..<Int.random(in: 0..<80, using: &generator)).map { _ in
            UInt8.random(in: 0...255, using: &generator)
          })
      case 8: return .buffer([1, 2, 3])
      case 9: return .none
      default:
        return .package((0..<Int.random(in: 0..<24, using: &generator)).map { _ in object(depth - 1) })
      }
    }
    let environment = Environment()
    let manager = Manager(id: 5, properties: ["acpi.hid": .string("PNP0C0A")])
    let firmware = Scripted([:])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIBatteryDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let battery = try XCTUnwrap(driver.unit)

    var decoded = 0
    for round in 0..<4000 {
      // Mostly packages of about the right length, so that decoding gets
      // past the first check.
      firmware.objects = [
        "_STA": .success(.integer(round % 7 == 0 ? UInt64.random(in: 0...0x1f, using: &generator) : 0x1f)),
        "_BIX": .success(.package((0..<Int.random(in: 18..<22, using: &generator)).map { _ in object(1) })),
        "_BIF": .success(.package((0..<Int.random(in: 11..<15, using: &generator)).map { _ in object(1) })),
        "_BST": .success(.package((0..<Int.random(in: 3..<6, using: &generator)).map { _ in object(1) })),
        "_BTP": .success(.none),
      ]
      if round % 5 == 0 { firmware.objects["_BIX"] = nil }
      if round % 11 == 0 { firmware.objects["_BST"] = .success(object(2)) }
      battery.notified(0x81)
      let reading = try battery.reading().get().reading
      if let percent = reading.percent {
        XCTAssertLessThanOrEqual(percent, 100)
        decoded += 1
      }
      if !reading.present {
        XCTAssertEqual(reading, .absent)
      }
      if reading.state != .discharging { XCTAssertNil(reading.secondsToEmpty) }
      if reading.state != .charging { XCTAssertNil(reading.secondsToFull) }
      if let information = try battery.information().get() {
        for label in [information.model, information.serial, information.chemistry, information.manufacturer] {
          XCTAssertLessThanOrEqual(label.utf8.count, BatteryInformation.labelBytes)
        }
        _ = battery.setAlert(atPercent: UInt32.random(in: 0...120, using: &generator))
      }
      let summary = PowerSupplySummary(batteries: [reading, reading], chargers: [])
      if let percent = summary.batteryPercent { XCTAssertLessThanOrEqual(percent, 100) }
    }
    // The generator reaches well-formed answers too.
    XCTAssertGreaterThan(decoded, 0)
  }
}
