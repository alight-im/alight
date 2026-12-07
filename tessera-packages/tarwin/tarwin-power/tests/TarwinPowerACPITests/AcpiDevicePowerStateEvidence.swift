import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedPowerStateEvidence {
  var counts: AcpiDevicePowerStateEvidenceTables
  var devices: [AcpiDevicePowerStateEvidence]
}

private func decodePowerStateEvidence(
  _ acpi: inout Firmware, deviceCapacity: Int = 64
) -> Result<DecodedPowerStateEvidence, AcpiDevicePowerStateEvidenceFailure> {
  let devices = UnsafeMutableBufferPointer<AcpiDevicePowerStateEvidence>.allocate(
    capacity: deviceCapacity)
  defer { devices.deallocate() }
  return acpiDevicePowerStateEvidence(&acpi, devices: devices).map {
    DecodedPowerStateEvidence(
      counts: $0, devices: Array(devices[0..<$0.deviceCount]))
  }
}

private func stateInteger(_ name: String, _ value: UInt32) -> [UInt8] {
  wakeName(name, wakeInteger(value))
}

private func validStateEvidenceTable() -> [UInt8] {
  wakeDefinitionBlock(
    wakeDevice(
      "PDV0",
      amlMethod("_IRC", arguments: 0, body: [])
        + stateInteger("_S1D", 2) + stateInteger("_S2D", 3)
        + stateInteger("_S0W", 4) + stateInteger("_S1W", 3) + stateInteger("_S2W", 4)
        + stateInteger("_DSC", 4)
        + wakeName("_PR3", wakePackage([])))
      + wakeDevice("PDV1", amlMethod("_IRC", arguments: 0, body: []))
      + wakeDevice("PDV2", []))
}

final class AcpiDevicePowerStateEvidenceTests: XCTestCase {
  func testStateEvidenceDecodesExactFieldsAndSkipsDevicesWithoutObjects() throws {
    var acpi = loaded(validStateEvidenceTable())
    let decoded = try decodePowerStateEvidence(&acpi).get()

    XCTAssertEqual(decoded.counts.deviceCount, 2)
    let first = decoded.devices[0]
    XCTAssertTrue(
      first.inrushCurrent && first.s1DState == 2 && first.s2DState == 3
        && first.s3DState == nil && first.s4DState == nil && first.s0WakeDState == 4
        && first.s1WakeDState == 3 && first.s2WakeDState == 4
        && first.s3WakeDState == nil && first.s4WakeDState == nil
        && first.configurationDState == 4)
    XCTAssertTrue(decoded.devices[1].inrushCurrent && decoded.devices[1].s1DState == nil)
    XCTAssertFalse(
      decoded.devices.contains {
        String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) == "\\_SB_.PDV2"
      })
  }

  func testMalformedRangesAndWakeShallowerThanSleepStateAreRefused() throws {
    let cases: [[UInt8]] = [
      stateInteger("_S1D", 4),
      stateInteger("_S1W", 5),
      stateInteger("_S1D", 3) + stateInteger("_S1W", 2),
      wakeName("_S2D", wakeString("bad")),
      stateInteger("_S4D", 1) + stateInteger("_S4W", 0),
    ]
    for body in cases {
      var acpi = loaded(wakeDefinitionBlock(wakeDevice("PDV0", body)))
      XCTAssertEqual(decodePowerStateEvidence(&acpi).failure, .malformedStateEvidence)
    }
  }

  func testConfigurationStateMustBeSupportedAndD3ColdRequiresPR3() throws {
    for body in [
      stateInteger("_DSC", 4),
      stateInteger("_DSC", 2),
      stateInteger("_DSC", 3),
    ] {
      var acpi = loaded(wakeDefinitionBlock(wakeDevice("PDV0", body)))
      XCTAssertEqual(decodePowerStateEvidence(&acpi).failure, .malformedStateEvidence)
    }

    for (body, expected) in [
      (stateInteger("_DSC", 0), UInt8(0)),
      (stateInteger("_DSC", 2) + wakeName("_PR2", wakePackage([])), UInt8(2)),
      (stateInteger("_DSC", 3) + amlMethod("_PS3", arguments: 0, body: []), UInt8(3)),
      (stateInteger("_DSC", 4) + wakeName("_PR3", wakePackage([])), UInt8(4)),
    ] {
      var acpi = loaded(wakeDefinitionBlock(wakeDevice("PDV0", body)))
      XCTAssertEqual(
        try decodePowerStateEvidence(&acpi).get().devices[0].configurationDState, expected)
    }
  }

  func testCapacityFailureLeavesOutputStorageUntouched() throws {
    var complete = loaded(validStateEvidenceTable())
    let decoded = try decodePowerStateEvidence(&complete).get()
    var acpi = loaded(validStateEvidenceTable())
    let devices = UnsafeMutableBufferPointer<AcpiDevicePowerStateEvidence>.allocate(capacity: 1)
    defer { devices.deallocate() }
    devices.initializeElement(at: 0, to: decoded.devices[0])

    XCTAssertEqual(acpiDevicePowerStateEvidence(&acpi, devices: devices).failure, .capacity)
    XCTAssertEqual(devices[0], decoded.devices[0])
  }

  private func manyStateEvidenceDevices(count: Int) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    var objects: [UInt8] = []
    for position in 0..<count {
      let name = String(decoding: [
        UInt8(ascii: "P"), digits[position >> 8 & 0xf], digits[position >> 4 & 0xf],
        digits[position & 0xf],
      ], as: UTF8.self)
      objects += wakeDevice(
        name,
        stateInteger("_S1D", 1) + stateInteger("_S1W", 2) + stateInteger("_DSC", 0))
    }
    return wakeDefinitionBlock(objects)
  }

  /// Namespace walking and row publication stay linear in evidence rows.
  func testDecodeScalesWithEvidenceRowsNotWithCountSquared() throws {
    func nanosecondsPerRow(_ count: Int) throws -> Double {
      var acpi = loaded(manyStateEvidenceDevices(count: count))
      let devices = UnsafeMutableBufferPointer<AcpiDevicePowerStateEvidence>.allocate(
        capacity: count)
      defer { devices.deallocate() }
      var best = Double.infinity
      for _ in 0..<4 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let tables = try acpiDevicePowerStateEvidence(&acpi, devices: devices).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(tables.deviceCount, count)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(1_024)
    print("ACPI device power-state decode: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
