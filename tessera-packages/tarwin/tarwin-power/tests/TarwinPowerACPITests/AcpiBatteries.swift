import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedBatteries {
  var counts: AcpiBatteryInformationTables
  var batteries: [AcpiBatteryInformation]
  var bytes: [UInt8]
}

private func decodeBatteries(
  _ acpi: inout Firmware, batteryCapacity: Int = 16, byteCapacity: Int = 4_096
) -> Result<DecodedBatteries, AcpiBatteryFailure> {
  let batteries = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: batteryCapacity)
  let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: byteCapacity)
  defer {
    batteries.deallocate()
    bytes.deallocate()
  }
  return acpiBatteryInformation(&acpi, batteries: batteries, stringBytes: bytes).map {
    DecodedBatteries(
      counts: $0, batteries: Array(batteries[0..<$0.batteryCount]),
      bytes: Array(bytes[0..<$0.stringByteCount]))
  }
}

private func batteryStatusPackage(
  state: UInt32 = 9, rate: UInt32 = 2_500, capacity: UInt32 = 31_000, voltage: UInt32 = 11_800
) -> [UInt8] {
  wakePackage([wakeInteger(state), wakeInteger(rate), wakeInteger(capacity), wakeInteger(voltage)])
}

private func batteryStatusMethod(
  state: UInt32 = 9, rate: UInt32 = 2_500, capacity: UInt32 = 31_000, voltage: UInt32 = 11_800
) -> [UInt8] {
  wakeMethod0("_BST", returning: batteryStatusPackage(state: state, rate: rate, capacity: capacity, voltage: voltage))
}

private func batteryLegacyInformation(designCapacity: UInt32 = 50_000) -> [UInt8] {
  wakeName(
    "_BIF",
    wakePackage([
      wakeInteger(0), wakeInteger(designCapacity), wakeInteger(48_000), wakeInteger(1),
      wakeInteger(12_000), wakeInteger(5_000), wakeInteger(2_000), wakeInteger(100),
      wakeInteger(200), wakeString("Model-7"), wakeString("Serial-9"), wakeString("LION"),
      wakeString("Tarwin"),
    ]))
}

private func batteryExtendedInformation(
  revision: UInt32 = 1, designCapacity: UInt32 = 50_000, includeSwapping: Bool = true
) -> [UInt8] {
  var elements = [
    wakeInteger(revision), wakeInteger(0), wakeInteger(designCapacity), wakeInteger(48_000),
    wakeInteger(1), wakeInteger(12_000), wakeInteger(5_000), wakeInteger(2_000),
    wakeInteger(80), wakeInteger(95_000), wakeInteger(1_000), wakeInteger(100),
    wakeInteger(5_000), wakeInteger(1_000), wakeInteger(100), wakeInteger(200),
    wakeString("Model-7"), wakeString("Serial-9"), wakeString("LION"), wakeString("Tarwin"),
  ]
  if includeSwapping { elements.append(wakeInteger(1)) }
  return wakeName("_BIX", wakePackage(elements))
}

private func validBatteryTable() -> [UInt8] {
  wakeDefinitionBlock(
    wakeDevice(
      "BAT0",
      batteryExtendedInformation() + batteryLegacyInformation() + batteryStatusMethod())
      + wakeDevice("BAT1", batteryLegacyInformation(designCapacity: 44_000) + batteryStatusMethod(state: 2)))
}

private func slice(_ bytes: [UInt8], _ start: Int, _ count: Int) -> String {
  String(decoding: bytes[start..<(start + count)], as: UTF8.self)
}

final class AcpiBatteryTests: XCTestCase {
  func testBatteryInformationDecodesExactStaticRowsAndFlatStrings() throws {
    var acpi = loaded(validBatteryTable())
    let decoded = try decodeBatteries(&acpi).get()

    XCTAssertEqual(decoded.counts.batteryCount, 2)
    XCTAssertEqual(decoded.batteries[0].kind, .extended)
    XCTAssertEqual(decoded.batteries[0].revision, 1)
    XCTAssertEqual(decoded.batteries[0].powerUnit, .milliwattHours)
    XCTAssertEqual(decoded.batteries[0].technology, .secondary)
    XCTAssertEqual(decoded.batteries[0].designCapacity, 50_000)
    XCTAssertEqual(decoded.batteries[0].cycleCount, 80)
    XCTAssertEqual(decoded.batteries[0].measurementAccuracy, 95_000)
    XCTAssertEqual(decoded.batteries[0].maximumSamplingMilliseconds, 1_000)
    XCTAssertEqual(decoded.batteries[0].minimumSamplingMilliseconds, 100)
    XCTAssertEqual(decoded.batteries[0].maximumAveragingMilliseconds, 5_000)
    XCTAssertEqual(decoded.batteries[0].minimumAveragingMilliseconds, 1_000)
    XCTAssertEqual(decoded.batteries[0].swappingCapability, 1)
    XCTAssertEqual(
      slice(decoded.bytes, decoded.batteries[0].modelStart, decoded.batteries[0].modelCount),
      "Model-7")
    XCTAssertEqual(
      slice(decoded.bytes, decoded.batteries[0].serialStart, decoded.batteries[0].serialCount),
      "Serial-9")
    XCTAssertEqual(
      slice(decoded.bytes, decoded.batteries[0].batteryTypeStart, decoded.batteries[0].batteryTypeCount),
      "LION")
    XCTAssertEqual(
      slice(decoded.bytes, decoded.batteries[0].oemStart, decoded.batteries[0].oemCount),
      "Tarwin")

    XCTAssertEqual(decoded.batteries[1].kind, .legacy)
    XCTAssertNil(decoded.batteries[1].revision)
    XCTAssertNil(decoded.batteries[1].cycleCount)
    XCTAssertEqual(decoded.batteries[1].designCapacity, 44_000)
    XCTAssertEqual(
      decoded.batteries.map { String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) },
      ["\\_SB_.BAT0", "\\_SB_.BAT1"])
  }

  func testRevisionZeroBatteryInformationUsesTwentyElementPackage() throws {
    let table = wakeDefinitionBlock(
      wakeDevice(
        "BAT0",
        batteryExtendedInformation(revision: 0, includeSwapping: false) + batteryStatusMethod()))
    var acpi = loaded(table)
    let decoded = try decodeBatteries(&acpi).get()
    XCTAssertEqual(decoded.counts.batteryCount, 1)
    XCTAssertEqual(decoded.batteries[0].revision, 0)
    XCTAssertNil(decoded.batteries[0].swappingCapability)
    XCTAssertEqual(decoded.batteries[0].capacityGranularity1, 100)
    XCTAssertEqual(decoded.batteries[0].capacityGranularity2, 200)
    XCTAssertEqual(
      slice(decoded.bytes, decoded.batteries[0].modelStart, decoded.batteries[0].modelCount),
      "Model-7")
  }

  func testBatteryStatusEvaluatesMethodAndPreservesExactUnknownWords() throws {
    var acpi = loaded(validBatteryTable())
    let decoded = try decodeBatteries(&acpi).get()
    let first = try acpiBatteryStatus(&acpi, battery: decoded.batteries[0].node).get()
    XCTAssertEqual(first.stateBits, 9)
    XCTAssertTrue(first.discharging)
    XCTAssertFalse(first.charging)
    XCTAssertTrue(first.chargeLimiting)
    XCTAssertEqual(first.presentRate, 2_500)
    XCTAssertEqual(first.remainingCapacity, 31_000)
    XCTAssertEqual(first.presentVoltageMillivolts, 11_800)

    let table = wakeDefinitionBlock(
      wakeDevice(
        "BAT0",
        batteryExtendedInformation()
          + batteryStatusMethod(state: 0, rate: AcpiBatteryStatus.unknown, capacity: AcpiBatteryStatus.unknown,
            voltage: AcpiBatteryStatus.unknown)))
    var unknownACPI = loaded(table)
    let rows = try decodeBatteries(&unknownACPI).get()
    let unknown = try acpiBatteryStatus(&unknownACPI, battery: rows.batteries[0].node).get()
    XCTAssertTrue(unknown.rateIsUnknown)
    XCTAssertTrue(unknown.capacityIsUnknown)
    XCTAssertTrue(unknown.voltageIsUnknown)
  }

  func testContradictoryStaticInformationAndIncompleteBatteryAreMalformed() throws {
    let contradiction = wakeDefinitionBlock(
      wakeDevice(
        "BAT0",
        batteryExtendedInformation() + batteryLegacyInformation(designCapacity: 49_000)
          + batteryStatusMethod()))
    var first = loaded(contradiction)
    XCTAssertEqual(decodeBatteries(&first).failure, .malformedBattery)

    let missingStatus = wakeDefinitionBlock(
      wakeDevice("BAT0", batteryExtendedInformation()))
    var second = loaded(missingStatus)
    XCTAssertEqual(decodeBatteries(&second).failure, .malformedBattery)

    let statusOnly = wakeDefinitionBlock(wakeDevice("BAT0", batteryStatusMethod()))
    var third = loaded(statusOnly)
    XCTAssertEqual(decodeBatteries(&third).failure, .malformedBattery)
  }

  func testMalformedStaticShapesAndBatteryStatusBitsAreRefused() throws {
    let badUnit = wakeDefinitionBlock(
      wakeDevice(
        "BAT0",
        wakeName(
          "_BIX",
          wakePackage([
            wakeInteger(1), wakeInteger(2), wakeInteger(50_000), wakeInteger(48_000),
            wakeInteger(1), wakeInteger(12_000), wakeInteger(5_000), wakeInteger(2_000),
            wakeInteger(80), wakeInteger(95_000), wakeInteger(1_000), wakeInteger(100),
            wakeInteger(5_000), wakeInteger(1_000), wakeInteger(100), wakeInteger(200),
            wakeString("M"), wakeString("S"), wakeString("T"), wakeString("O"), wakeInteger(1),
          ])) + batteryStatusMethod()))
    var acpi = loaded(badUnit)
    XCTAssertEqual(decodeBatteries(&acpi).failure, .malformedBattery)

    let bothDirections = wakeDefinitionBlock(
      wakeDevice("BAT0", batteryExtendedInformation() + batteryStatusMethod(state: 3)))
    var statusACPI = loaded(bothDirections)
    let rows = try decodeBatteries(&statusACPI).get()
    XCTAssertEqual(acpiBatteryStatus(&statusACPI, battery: rows.batteries[0].node).failure, .malformedBattery)
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validBatteryTable())
    let decoded = try decodeBatteries(&complete).get()
    var acpi = loaded(validBatteryTable())
    let batteries = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 8)
    defer {
      batteries.deallocate()
      bytes.deallocate()
    }
    batteries.initializeElement(at: 0, to: decoded.batteries[0])
    bytes.initialize(repeating: 0x55)
    XCTAssertEqual(
      acpiBatteryInformation(&acpi, batteries: batteries, stringBytes: bytes).failure,
      .capacity)
    XCTAssertEqual(batteries[0], decoded.batteries[0])
    XCTAssertEqual(Array(bytes[0..<8]), Array(repeating: UInt8(0x55), count: 8))
  }

  /// Static battery scanning and string publication are linear in the number
  /// of batteries and their bytes. The measurement excludes AML table load.
  func testDecodeScalesWithBatteriesNotWithRowsSquared() throws {
    let digits = Array("0123456789ABCDEF".utf8)
    func table(_ count: Int) -> [UInt8] {
      var objects: [UInt8] = []
      for position in 0..<count {
        let name = String(decoding: [
          UInt8(ascii: "B"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
          digits[position & 0xf],
        ], as: UTF8.self)
        objects += wakeDevice(name, batteryLegacyInformation() + batteryStatusMethod())
      }
      return wakeDefinitionBlock(objects)
    }
    func nanosecondsPerBattery(_ count: Int) throws -> Double {
      var acpi = loaded(table(count))
      let batteries = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: count)
      let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count * 64)
      defer {
        batteries.deallocate()
        bytes.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<3 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiBatteryInformation(&acpi, batteries: batteries, stringBytes: bytes).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.batteryCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerBattery(64)
    let large = try nanosecondsPerBattery(1_024)
    print("ACPI battery decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 300) * 8)
  }
}
