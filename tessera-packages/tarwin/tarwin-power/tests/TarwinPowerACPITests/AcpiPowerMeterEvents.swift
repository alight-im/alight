import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func powerMeterEventCapabilities() -> [UInt8] {
  wakeName(
    "_PMC",
    wakePackage([
      wakeInteger(0x10f), wakeInteger(0), wakeInteger(1), wakeInteger(250),
      wakeInteger(10), wakeInteger(20), wakeInteger(100), wakeInteger(5),
      wakeInteger(0xffff_ffff), wakeInteger(100), wakeInteger(1_000),
      wakeString("PM-A"), wakeString("S42"), wakeString("TWN"),
    ]))
}

private func powerMeterEventIfChange(
  _ variable: String, _ value: UInt8, body: [UInt8]
) -> [UInt8] {
  // If (LEqual(variable, value)) { body }
  [0xa0]
    + wakePackageLength([0x93] + Array(variable.utf8) + wakeInteger(UInt32(value)) + body)
}

private func powerMeterEventIntegerMethod(
  _ name: String, variable: String, initial: UInt32, changed: UInt32
) -> [UInt8] {
  var body = powerMeterEventIfChange(
    variable, 1, body: wakeReturn(wakeInteger(changed)))
  body += powerMeterEventIfChange(variable, 2, body: wakeReturn(wakeString("bad")))
  body += wakeReturn(wakeInteger(initial))
  return wakeMethod(name, argumentCount: 0, body: body)
}

private func powerMeterEventDevice() -> [UInt8] {
  wakeDevice(
    "PM00",
    powerMeterEventCapabilities()
      + wakeName("_PMD", wakePackage([wakeRootReference(["_SB_", "CPU0"])]))
      + wakeName("PMCH", wakeInteger(0))
      + wakeName("HLCH", wakeInteger(0))
      + wakeName("AICH", wakeInteger(0))
      + wakeName("PTL0", wakeInteger(0))
      + powerMeterEventIntegerMethod("_PMM", variable: "PMCH", initial: 700, changed: 900)
      + powerMeterEventIntegerMethod("_GHL", variable: "HLCH", initial: 500, changed: 600)
      + powerMeterEventIntegerMethod("_GAI", variable: "AICH", initial: 40, changed: 80)
      + wakeMethod(
        "_PTP", argumentCount: 2,
        body: wakeStoreArgument(0, to: "PMCH") + wakeStoreArgument(1, to: "PTL0")
          + wakeReturn(wakeInteger(0)))
      + wakeMethod(
        "_SHL", argumentCount: 1,
        body: wakeStoreArgument(0, to: "HLCH") + wakeReturn(wakeInteger(0)))
      + wakeMethod(
        "_PAI", argumentCount: 1,
        body: wakeStoreArgument(0, to: "AICH") + wakeReturn(wakeInteger(0))))
}

private func powerMeterEventTable() -> [UInt8] {
  wakeDefinitionBlock(wakeDevice("CPU0", []) + powerMeterEventDevice())
}

private func withPowerMeterEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiPowerMeterEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiPowerMeterEventSlot](repeating: AcpiPowerMeterEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var meterBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try meterBuckets.withUnsafeMutableBufferPointer { meterBuffer in
        var table = AcpiPowerMeterEventTable(
          slots: slotBuffer, nodeBuckets: nodeBuffer, meterBuckets: meterBuffer)!
        return try body(&table)
      }
    }
  }
}

final class AcpiPowerMeterEventTests: XCTestCase {
  private func meterNode(_ acpi: inout Firmware) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array("\\_SB.PM00".utf8)))
  }

  func testCapabilityReevaluationUsesBootValidationAndFlatScratchStrings() throws {
    var acpi = loaded(powerMeterEventTable())
    let node = try meterNode(&acpi)
    let row = UnsafeMutableBufferPointer<AcpiPowerMeterCapabilities>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 128)
    defer {
      row.deallocate()
      bytes.deallocate()
    }

    let replacement = try acpiEvaluatePowerMeterCapabilities(
      &acpi, meter: node, row: row, stringBytes: bytes).get()
    let capabilities = try XCTUnwrap(replacement.capabilities)
    XCTAssertEqual(capabilities.supportedCapabilityBits, 0x10f)
    XCTAssertEqual(capabilities.measurementType, .output)
    XCTAssertEqual(capabilities.measurementAccuracy, 250)
    XCTAssertEqual(capabilities.measurementSamplingMilliseconds, 10)
    XCTAssertEqual(capabilities.minimumAveragingMilliseconds, 20)
    XCTAssertEqual(capabilities.maximumAveragingMilliseconds, 100)
    XCTAssertEqual(capabilities.hysteresisMargin, 5)
    XCTAssertTrue(capabilities.hardwareLimitConfigurable)
    XCTAssertEqual(capabilities.minimumHardwareLimit, 100)
    XCTAssertEqual(capabilities.maximumHardwareLimit, 1_000)
    XCTAssertEqual(capabilities.modelStart, 0)
    XCTAssertEqual(
      String(decoding: bytes[0..<capabilities.modelCount], as: UTF8.self), "PM-A")
    XCTAssertEqual(
      String(
        decoding: bytes[
          capabilities.serialStart..<(capabilities.serialStart + capabilities.serialCount)],
        as: UTF8.self),
      "S42")
    XCTAssertEqual(replacement.stringByteCount, "PM-AS42TWN".utf8.count)

    let tinyRow = UnsafeMutableBufferPointer<AcpiPowerMeterCapabilities>.allocate(capacity: 1)
    let tinyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 2)
    defer {
      tinyRow.deallocate()
      tinyBytes.deallocate()
    }
    tinyBytes.initialize(repeating: 0x55)
    XCTAssertEqual(
      acpiEvaluatePowerMeterCapabilities(&acpi, meter: node, row: tinyRow, stringBytes: tinyBytes)
        .failure,
      .capacity)
    XCTAssertEqual(Array(tinyBytes[0..<2]), [0x55, 0x55])

    var ordinary = loaded(wakeDefinitionBlock(wakeDevice("XDEV", [])))
    let ordinaryNode = try XCTUnwrap(ordinary.lookup(Array("\\_SB.XDEV".utf8)))
    let removal = try acpiEvaluatePowerMeterCapabilities(
      &ordinary, meter: ordinaryNode, row: row, stringBytes: bytes).get()
    XCTAssertNil(removal.capabilities)
    XCTAssertEqual(removal.stringByteCount, 0)
    XCTAssertEqual(
      acpiEvaluatePowerMeterCapabilities(
        &ordinary, meter: ordinary.root, row: row, stringBytes: bytes
      ).failure,
      .absent)
  }

  func testMeasurementNotifyRefreshesExactlyAndInvalidatesInsteadOfKeepingStaleInput() throws {
    var acpi = loaded(powerMeterEventTable())
    let node = try meterNode(&acpi)
    let initial = try acpiPowerMeterMeasurement(&acpi, meter: node).get()
    try withPowerMeterEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, meter: 0, measurement: initial, hardwareLimit: nil,
          averagingInterval: nil, capabilitiesValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x81),
        .measurementUnchanged(meter: 0, measurement: initial))

      _ = try acpiPowerMeterSetTripPoints(&acpi, meter: node, upper: 1, lower: 0).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x81),
        .measurementChanged(meter: 0, measurement: 900))
      XCTAssertEqual(table.state(meter: 0)?.measurement, 900)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x81),
        .measurementUnchanged(meter: 0, measurement: 900))

      _ = try acpiPowerMeterSetTripPoints(&acpi, meter: node, upper: 2, lower: 0).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x81),
        .measurementInvalidated(meter: 0, failure: .malformedPowerMeter))
      XCTAssertEqual(table.state(meter: 0)?.measurementValid, false)
      XCTAssertNil(table.state(meter: 0)?.measurement)

      _ = try acpiPowerMeterSetTripPoints(&acpi, meter: node, upper: 1, lower: 0).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x81),
        .measurementChanged(meter: 0, measurement: 900))
      XCTAssertEqual(table.state(meter: 0)?.measurementValid, true)
    }
  }

  func testHardwareLimitAveragingAndEnforcementNotificationsKeepDistinctMeanings() throws {
    var acpi = loaded(powerMeterEventTable())
    let node = try meterNode(&acpi)
    let limit = try acpiPowerMeterHardwareLimit(&acpi, meter: node).get()
    let interval = try acpiPowerMeterAveragingInterval(&acpi, meter: node).get()
    try withPowerMeterEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, meter: 0, measurement: nil, hardwareLimit: limit,
          averagingInterval: interval, capabilitiesValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x82),
        .hardwareLimitUnchanged(meter: 0, limit: limit))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x84),
        .averagingIntervalUnchanged(meter: 0, interval: interval))

      _ = try acpiPowerMeterSetHardwareLimit(&acpi, meter: node, limit: 1).get()
      _ = try acpiPowerMeterSetAveragingInterval(
        &acpi, meter: node, intervalMilliseconds: 1).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x82),
        .hardwareLimitChanged(meter: 0, limit: 600))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x84),
        .averagingIntervalChanged(meter: 0, interval: 80))

      _ = try acpiPowerMeterSetHardwareLimit(&acpi, meter: node, limit: 2).get()
      _ = try acpiPowerMeterSetAveragingInterval(
        &acpi, meter: node, intervalMilliseconds: 2).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x82),
        .hardwareLimitInvalidated(meter: 0, failure: .malformedPowerMeter))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x84),
        .averagingIntervalInvalidated(meter: 0, failure: .malformedPowerMeter))
      XCTAssertEqual(table.state(meter: 0)?.hardwareLimitValid, false)
      XCTAssertEqual(table.state(meter: 0)?.averagingIntervalValid, false)

      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83), .hardwareLimitEnforced(meter: 0))
      XCTAssertEqual(table.notify(&acpi, node: node, value: 0x85), .unsupportedNotify(0x85))
      XCTAssertEqual(table.notify(&acpi, node: acpi.root, value: 0x81), .unboundNode)
    }
  }

  func testCapabilitiesNotificationInvalidatesUntilReplacementCommit() throws {
    var acpi = loaded(powerMeterEventTable())
    let node = try meterNode(&acpi)
    try withPowerMeterEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, meter: 0, measurement: nil, hardwareLimit: nil,
          averagingInterval: nil, capabilitiesValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80), .capabilitiesChanged(meter: 0))
      XCTAssertEqual(table.state(meter: 0)?.capabilitiesValid, false)

      let row = UnsafeMutableBufferPointer<AcpiPowerMeterCapabilities>.allocate(capacity: 1)
      let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 128)
      defer {
        row.deallocate()
        bytes.deallocate()
      }
      let replacement = try acpiEvaluatePowerMeterCapabilities(
        &acpi, meter: node, row: row, stringBytes: bytes).get()
      XCTAssertNotNil(replacement.capabilities)
      XCTAssertTrue(table.commitCapabilities(meter: 0))
      XCTAssertEqual(table.state(meter: 0)?.capabilitiesValid, true)
    }
  }

  func testDuplicateRoutesAreRefusedAndUnbindRemovesExactlyOneMeter() throws {
    var acpi = loaded(powerMeterEventTable())
    let node = try meterNode(&acpi)
    try withPowerMeterEventTable(2) { table in
      XCTAssertTrue(
        table.bind(
          node: node, meter: 0, measurement: nil, hardwareLimit: nil,
          averagingInterval: nil, capabilitiesValid: true))
      XCTAssertFalse(
        table.bind(
          node: node, meter: 1, measurement: nil, hardwareLimit: nil,
          averagingInterval: nil, capabilitiesValid: true))
      XCTAssertFalse(
        table.bind(
          node: AcpiNodeID(index: node.index + 1, generation: node.generation), meter: 0,
          measurement: nil, hardwareLimit: nil, averagingInterval: nil,
          capabilitiesValid: true))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.binding(node: node)?.meter, 0)
      XCTAssertEqual(table.binding(meter: 0)?.node, node)
      XCTAssertTrue(table.unbind(meter: 0))
      XCTAssertNil(table.binding(node: node))
      XCTAssertNil(table.state(meter: 0))
      XCTAssertFalse(table.unbind(meter: 0))
      XCTAssertEqual(table.count, 0)
    }
  }

  /// Event dispatch is notifier-path lookup work. The fixed node hash keeps
  /// lookup level as meter count grows; scanning rows or empty capacity
  /// diverges.
  func testPowerMeterEventLookupCostDoesNotGrowWithCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      try withPowerMeterEventTable(count) { table in
        var targets: [AcpiNodeID] = []
        for index in 0..<count {
          let node = AcpiNodeID(index: Int32(index + 1), generation: 1)
          targets.append(node)
          XCTAssertTrue(
            table.bind(
              node: node, meter: UInt32(index), measurement: nil, hardwareLimit: nil,
              averagingInterval: nil, capabilitiesValid: true))
        }
        var best = UInt64.max
        for _ in 0..<5 {
          let start = nanoseconds()
          var found = 0
          for _ in 0..<20 {
            for target in targets where table.binding(node: target) != nil { found += 1 }
          }
          let elapsed = nanoseconds() - start
          XCTAssertEqual(found, count * 20)
          best = min(best, elapsed)
        }
        return Double(best) / Double(count * 20)
      }
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("ACPI power-meter event lookup: \(small) ns at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }
}
