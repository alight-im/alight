import TarwinFirmware
import XCTest

@testable import TarwinPowerACPI

private struct DecodedPowerMeters {
  var counts: AcpiPowerMeterTables
  var meters: [AcpiPowerMeter]
  var bytes: [UInt8]
  var metered: [AcpiNodeID]

  func text(_ row: AcpiPowerMeter, start: Int, count: Int) -> String {
    String(decoding: bytes[start..<(start + count)], as: UTF8.self)
  }
}

private func decodePowerMeters(
  _ acpi: inout Firmware, meterCapacity: Int = 16, byteCapacity: Int = 1_024,
  referenceCapacity: Int = 32
) -> Result<DecodedPowerMeters, AcpiPowerMeterFailure> {
  let meters = UnsafeMutableBufferPointer<AcpiPowerMeter>.allocate(capacity: meterCapacity)
  let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: byteCapacity)
  let metered = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: referenceCapacity)
  defer {
    meters.deallocate()
    bytes.deallocate()
    metered.deallocate()
  }
  return acpiPowerMeters(
    &acpi, meters: meters, stringBytes: bytes, meteredDevices: metered
  ).map {
    DecodedPowerMeters(
      counts: $0, meters: Array(meters[0..<$0.meterCount]),
      bytes: Array(bytes[0..<$0.stringByteCount]),
      metered: Array(metered[0..<$0.meteredReferenceCount]))
  }
}

private func powerMeterCapabilities(
  capabilities: UInt32 = 0x10f, unit: UInt32 = 0, type: UInt32 = 1,
  accuracy: UInt32 = 250, sampling: UInt32 = 10, minimumAveraging: UInt32 = 20,
  maximumAveraging: UInt32 = 100, hysteresis: UInt32 = 5,
  configurable: UInt32 = 0xffff_ffff, minimumLimit: UInt32 = 100,
  maximumLimit: UInt32 = 1_000, model: String = "PM-A", serial: String = "S42",
  oem: String = "TWN"
) -> [UInt8] {
  wakeName(
    "_PMC",
    wakePackage([
      wakeInteger(capabilities), wakeInteger(unit), wakeInteger(type), wakeInteger(accuracy),
      wakeInteger(sampling), wakeInteger(minimumAveraging), wakeInteger(maximumAveraging),
      wakeInteger(hysteresis), wakeInteger(configurable), wakeInteger(minimumLimit),
      wakeInteger(maximumLimit), wakeString(model), wakeString(serial), wakeString(oem),
    ]))
}

private func powerMeterDevice(
  _ name: String = "PM00", includeCapabilities: Bool = true,
  includeMeteredDevices: Bool = true, capabilitiesBody: [UInt8]? = nil
) -> [UInt8] {
  var body = capabilitiesBody ?? powerMeterCapabilities()
  if !includeCapabilities { body = [] }
  if includeMeteredDevices {
    body += wakeName(
      "_PMD",
      wakePackage([
        wakeRootReference(["_SB_", "CPU0"]), wakeRootReference(["_SB_", "GPU0"]),
      ]))
  }
  body += wakeName("PTU0", wakeInteger(0xaaaa_1001))
  body += wakeName("PTL0", wakeInteger(0xaaaa_1002))
  body += wakeMethod(
    "_PTP", argumentCount: 2,
    body: wakeStoreArgument(0, to: "PTU0") + wakeStoreArgument(1, to: "PTL0")
      + wakeReturn(wakeInteger(1)))
  body += wakeName("PAI0", wakeInteger(0xaaaa_1003))
  body += wakeMethod(
    "_PAI", argumentCount: 1,
    body: wakeStoreArgument(0, to: "PAI0") + wakeReturn(wakeInteger(2)))
  body += wakeName("SHL0", wakeInteger(0xaaaa_1004))
  body += wakeMethod(
    "_SHL", argumentCount: 1,
    body: wakeStoreArgument(0, to: "SHL0") + wakeReturn(wakeInteger(3)))
  body += wakeMethod0("_PMM", returning: wakeInteger(700))
  body += wakeMethod0("_GAI", returning: wakeInteger(40))
  body += wakeMethod0("_GHL", returning: wakeInteger(500))
  return wakeDevice(name, body)
}

private func powerMeterTable(deviceBody: [UInt8]) -> [UInt8] {
  wakeDefinitionBlock(wakeDevice("CPU0", []) + wakeDevice("GPU0", []) + deviceBody)
}

final class AcpiPowerMeterTests: XCTestCase {
  private func objectInteger(_ acpi: inout Firmware, _ path: String) -> UInt64? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.integer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value
  }

  func testStaticCapabilitiesAndMeteredTopologyAreExact() throws {
    var acpi = loaded(powerMeterTable(deviceBody: powerMeterDevice()))
    let decoded = try decodePowerMeters(&acpi).get()
    XCTAssertEqual(decoded.counts.meterCount, 1)
    let meter = try XCTUnwrap(decoded.meters.first)
    XCTAssertEqual(meter.supportedCapabilityBits, 0x10f)
    XCTAssertEqual(meter.measurementType, .output)
    XCTAssertEqual(meter.measurementAccuracy, 250)
    XCTAssertEqual(meter.measurementSamplingMilliseconds, 10)
    XCTAssertEqual(meter.minimumAveragingMilliseconds, 20)
    XCTAssertEqual(meter.maximumAveragingMilliseconds, 100)
    XCTAssertEqual(meter.hysteresisMargin, 5)
    XCTAssertTrue(meter.hardwareLimitConfigurable)
    XCTAssertEqual(meter.minimumHardwareLimit, 100)
    XCTAssertEqual(meter.maximumHardwareLimit, 1_000)
    XCTAssertEqual(decoded.text(meter, start: meter.modelStart, count: meter.modelCount), "PM-A")
    XCTAssertEqual(decoded.text(meter, start: meter.serialStart, count: meter.serialCount), "S42")
    XCTAssertEqual(decoded.text(meter, start: meter.oemStart, count: meter.oemCount), "TWN")
    XCTAssertEqual(meter.meteredCount, 2)
    XCTAssertEqual(decoded.metered.count, 2)
    XCTAssertEqual(decoded.metered[0], acpi.lookup(Array("\\_SB.CPU0".utf8)))
    XCTAssertEqual(decoded.metered[1], acpi.lookup(Array("\\_SB.GPU0".utf8)))
  }

  func testRuntimeMeasurementsAndControlsPreserveExactDwords() throws {
    var acpi = loaded(powerMeterTable(deviceBody: powerMeterDevice()))
    let meter = try XCTUnwrap(acpi.lookup(Array("\\_SB.PM00".utf8)))

    XCTAssertEqual(try acpiPowerMeterMeasurement(&acpi, meter: meter).get(), 700)
    XCTAssertEqual(try acpiPowerMeterAveragingInterval(&acpi, meter: meter).get(), 40)
    XCTAssertEqual(try acpiPowerMeterHardwareLimit(&acpi, meter: meter).get(), 500)
    XCTAssertEqual(
      try acpiPowerMeterSetTripPoints(&acpi, meter: meter, upper: 900, lower: 300).get(), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PTU0"), 900)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PTL0"), 300)
    XCTAssertEqual(
      try acpiPowerMeterSetAveragingInterval(&acpi, meter: meter, intervalMilliseconds: 80).get(),
      2)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PAI0"), 80)
    XCTAssertEqual(
      try acpiPowerMeterSetHardwareLimit(
        &acpi, meter: meter, limit: 600, minimum: 100, maximum: 1_000).get(), 3)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.SHL0"), 600)
  }

  func testInvalidControlsFailClosedBeforeFirmwareMutation() throws {
    var acpi = loaded(powerMeterTable(deviceBody: powerMeterDevice()))
    let meter = try XCTUnwrap(acpi.lookup(Array("\\_SB.PM00".utf8)))

    XCTAssertEqual(
      acpiPowerMeterSetTripPoints(&acpi, meter: meter, upper: 299, lower: 300),
      .failure(.invalidInput))
    XCTAssertEqual(
      acpiPowerMeterSetHardwareLimit(&acpi, meter: meter, limit: 99, minimum: 100, maximum: 1_000),
      .failure(.invalidInput))
    XCTAssertEqual(
      acpiPowerMeterSetHardwareLimit(
        &acpi, meter: meter, limit: 1_001, minimum: 100, maximum: 1_000),
      .failure(.invalidInput))
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PTU0"), 0xaaaa_1001)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PTL0"), 0xaaaa_1002)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.PAI0"), 0xaaaa_1003)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.PM00.SHL0"), 0xaaaa_1004)
  }

  func testMalformedStaticEvidenceFailsClosed() throws {
    var missingCapabilities = loaded(
      powerMeterTable(deviceBody: powerMeterDevice(includeCapabilities: false)))
    XCTAssertEqual(decodePowerMeters(&missingCapabilities).failure, .malformedPowerMeter)

    var badUnit = loaded(
      powerMeterTable(deviceBody: powerMeterDevice(capabilitiesBody: powerMeterCapabilities(unit: 1))))
    XCTAssertEqual(decodePowerMeters(&badUnit).failure, .malformedPowerMeter)

    var badType = loaded(
      powerMeterTable(deviceBody: powerMeterDevice(capabilitiesBody: powerMeterCapabilities(type: 2))))
    XCTAssertEqual(decodePowerMeters(&badType).failure, .malformedPowerMeter)

    var reservedBits = loaded(
      powerMeterTable(
        deviceBody: powerMeterDevice(capabilitiesBody: powerMeterCapabilities(capabilities: 0x20))))
    XCTAssertEqual(decodePowerMeters(&reservedBits).failure, .malformedPowerMeter)

    var backwardsAveraging = loaded(
      powerMeterTable(
        deviceBody: powerMeterDevice(
          capabilitiesBody: powerMeterCapabilities(minimumAveraging: 101, maximumAveraging: 100))))
    XCTAssertEqual(decodePowerMeters(&backwardsAveraging).failure, .malformedPowerMeter)
  }

  func testCapacityFailurePublishesNothing() throws {
    var acpi = loaded(powerMeterTable(deviceBody: powerMeterDevice()))
    let meters = UnsafeMutableBufferPointer<AcpiPowerMeter>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4)
    let metered = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 2)
    defer {
      meters.deallocate()
      bytes.deallocate()
      metered.deallocate()
    }
    for index in bytes.indices { bytes.initializeElement(at: index, to: 0x55) }
    XCTAssertEqual(
      acpiPowerMeters(&acpi, meters: meters, stringBytes: bytes, meteredDevices: metered),
      .failure(.capacity))
    XCTAssertEqual(Array(bytes[0..<4]), Array(repeating: UInt8(0x55), count: 4))
  }

  /// Scanning power meters remains linear in rows and topology bytes. AML
  /// table loading is outside the measured region.
  func testDecodeScalesWithMetersNotWithRowsSquared() throws {
    let digits = Array("0123456789ABCDEF".utf8)
    func table(_ count: Int) -> [UInt8] {
      var objects = wakeDevice("CPU0", []) + wakeDevice("GPU0", [])
      for position in 0..<count {
        let name = String(decoding: [
          UInt8(ascii: "M"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
          digits[position & 0xf],
        ], as: UTF8.self)
        objects += powerMeterDevice(
          name, includeMeteredDevices: false,
          capabilitiesBody: powerMeterCapabilities(
            model: "M\(position % 10)", serial: "S\(position % 10)", oem: "TWN"))
      }
      return wakeDefinitionBlock(objects)
    }
    func nanosecondsPerMeter(_ count: Int) throws -> Double {
      var acpi = loaded(table(count))
      let meters = UnsafeMutableBufferPointer<AcpiPowerMeter>.allocate(capacity: count)
      let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count * 24)
      let metered = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
      defer {
        meters.deallocate()
        bytes.deallocate()
        metered.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<3 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiPowerMeters(
          &acpi, meters: meters, stringBytes: bytes, meteredDevices: metered
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.meterCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerMeter(64)
    let large = try nanosecondsPerMeter(1_024)
    print("ACPI power meter decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 300) * 8)
  }
}
