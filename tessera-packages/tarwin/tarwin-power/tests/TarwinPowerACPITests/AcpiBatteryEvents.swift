import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func batteryEventStatusPackage(
  state: UInt32, rate: UInt32, capacity: UInt32, voltage: UInt32
) -> [UInt8] {
  wakePackage([wakeInteger(state), wakeInteger(rate), wakeInteger(capacity), wakeInteger(voltage)])
}

private func batteryEventMaintenancePackage(
  status: UInt32, capabilities: UInt32 = 0x3f
) -> [UInt8] {
  wakePackage([
    wakeInteger(status), wakeInteger(capabilities), wakeInteger(7), wakeInteger(3_600),
    wakeInteger(21_600),
  ])
}

private func batteryEventLegacyInformation() -> [UInt8] {
  wakeName(
    "_BIF",
    wakePackage([
      wakeInteger(0), wakeInteger(50_000), wakeInteger(48_000), wakeInteger(1),
      wakeInteger(12_000), wakeInteger(5_000), wakeInteger(2_000), wakeInteger(100),
      wakeInteger(200), wakeString("Model-7"), wakeString("Serial-9"), wakeString("LION"),
      wakeString("Tarwin"),
    ]))
}

private func batteryEventExtendedInformation() -> [UInt8] {
  wakeName(
    "_BIX",
    wakePackage([
      wakeInteger(1), wakeInteger(0), wakeInteger(50_000), wakeInteger(48_000),
      wakeInteger(1), wakeInteger(12_000), wakeInteger(5_000), wakeInteger(2_000),
      wakeInteger(80), wakeInteger(95_000), wakeInteger(1_000), wakeInteger(100),
      wakeInteger(5_000), wakeInteger(1_000), wakeInteger(100), wakeInteger(200),
      wakeString("Model-7"), wakeString("Serial-9"), wakeString("LION"),
      wakeString("Tarwin"), wakeInteger(1),
    ]))
}

private func batteryEventIfChange(_ value: UInt8, body: [UInt8]) -> [UInt8] {
  // If (LEqual(BCHG, value)) { body }
  [0xa0] + wakePackageLength([0x93] + Array("BCHG".utf8) + wakeInteger(UInt32(value)) + body)
}

private func batteryEventMethod(
  _ name: String, initial: [UInt8], changed: [UInt8], malformed: [UInt8]
) -> [UInt8] {
  var body = batteryEventIfChange(1, body: [0xa4] + changed)
  body += batteryEventIfChange(2, body: [0xa4] + malformed)
  body += [0xa4] + initial
  return [0x14] + wakePackageLength(Array(name.utf8) + [0] + body)
}

private func batteryEventDevice() -> [UInt8] {
  let initialStatus = batteryEventStatusPackage(
    state: 1, rate: 100, capacity: 4_000, voltage: 12_000)
  let changedStatus = batteryEventStatusPackage(
    state: 2, rate: 200, capacity: 3_500, voltage: 11_900)
  let malformedStatus = batteryEventStatusPackage(
    state: 3, rate: 200, capacity: 3_500, voltage: 11_900)
  let initialMaintenance = batteryEventMaintenancePackage(status: 0x10)
  let changedMaintenance = batteryEventMaintenancePackage(status: 0x20)
  let malformedMaintenance = batteryEventMaintenancePackage(status: 0x2b)
  return wakeDevice(
    "BAT0",
    batteryEventExtendedInformation() + batteryEventLegacyInformation()
      + wakeName("BCHG", wakeInteger(0))
      + batteryEventMethod(
        "_BST", initial: initialStatus, changed: changedStatus,
        malformed: malformedStatus)
      + batteryEventMethod(
        "_BMD", initial: initialMaintenance, changed: changedMaintenance,
        malformed: malformedMaintenance)
      + wakeMethod("_BMC", argumentCount: 1, body: wakeStoreArgument(0, to: "BCHG")))
}

private func withBatteryEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiBatteryEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiBatteryEventSlot](repeating: AcpiBatteryEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var batteryBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try batteryBuckets.withUnsafeMutableBufferPointer { batteryBuffer in
        var table = AcpiBatteryEventTable(
          slots: slotBuffer, nodeBuckets: nodeBuffer, batteryBuckets: batteryBuffer)!
        return try body(&table)
      }
    }
  }
}

final class AcpiBatteryEventTests: XCTestCase {
  private func batteryNode(_ acpi: inout Firmware) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array("\\_SB.BAT0".utf8)))
  }

  func testStaticInformationReevaluationUsesBootValidationAndFlatScratchStrings() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryEventDevice()))
    let node = try batteryNode(&acpi)
    let row = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 128)
    defer {
      row.deallocate()
      bytes.deallocate()
    }

    let replacement = try acpiEvaluateBatteryInformation(
      &acpi, battery: node, row: row, stringBytes: bytes).get()
    let information = try XCTUnwrap(replacement.information)
    XCTAssertEqual(information.kind, .extended)
    XCTAssertEqual(information.powerUnit, .milliwattHours)
    XCTAssertEqual(information.designCapacity, 50_000)
    XCTAssertEqual(information.lastFullChargeCapacity, 48_000)
    XCTAssertEqual(information.cycleCount, 80)
    XCTAssertEqual(information.measurementAccuracy, 95_000)
    XCTAssertEqual(information.swappingCapability, 1)
    XCTAssertEqual(information.modelStart, 0)
    XCTAssertEqual(
      String(decoding: bytes[0..<information.modelCount], as: UTF8.self), "Model-7")
    XCTAssertEqual(
      String(
        decoding: bytes[
          information.serialStart..<(information.serialStart + information.serialCount)],
        as: UTF8.self),
      "Serial-9")
    XCTAssertEqual(replacement.stringByteCount, "Model-7Serial-9LIONTarwin".utf8.count)

    let tinyRow = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: 1)
    let tinyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 2)
    defer {
      tinyRow.deallocate()
      tinyBytes.deallocate()
    }
    tinyBytes.initialize(repeating: 0x55)
    XCTAssertEqual(
      acpiEvaluateBatteryInformation(&acpi, battery: node, row: tinyRow, stringBytes: tinyBytes)
        .failure,
      .capacity)
    XCTAssertEqual(Array(tinyBytes[0..<2]), [0x55, 0x55])

    var ordinary = loaded(wakeDefinitionBlock(wakeDevice("XDEV", [])))
    let ordinaryNode = try XCTUnwrap(ordinary.lookup(Array("\\_SB.XDEV".utf8)))
    let removal = try acpiEvaluateBatteryInformation(
      &ordinary, battery: ordinaryNode, row: row, stringBytes: bytes).get()
    XCTAssertNil(removal.information)
    XCTAssertEqual(removal.stringByteCount, 0)
    XCTAssertEqual(
      acpiEvaluateBatteryInformation(
        &ordinary, battery: ordinary.root, row: row, stringBytes: bytes
      ).failure,
      .absent)
  }

  func testStatusNotifyRefreshesExactlyAndInvalidatesInsteadOfKeepingStaleInput() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryEventDevice()))
    let node = try batteryNode(&acpi)
    let initial = try acpiBatteryStatus(&acpi, battery: node).get()
    try withBatteryEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, battery: 0, status: initial, maintenance: nil,
          informationValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80),
        .statusUnchanged(battery: 0, status: initial))

      try acpiBatteryMaintenanceControl(&acpi, battery: node, controlBits: 1).get()
      guard case .statusChanged(0, let changed) = table.notify(&acpi, node: node, value: 0x80)
      else { return XCTFail("the replacement battery status was not reported atomically") }
      XCTAssertEqual(changed.stateBits, 2)
      XCTAssertEqual(changed.presentRate, 200)
      XCTAssertEqual(table.state(battery: 0)?.status, changed)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80),
        .statusUnchanged(battery: 0, status: changed))

      try acpiBatteryMaintenanceControl(&acpi, battery: node, controlBits: 2).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80),
        .statusInvalidated(battery: 0, failure: .malformedBattery))
      XCTAssertEqual(table.state(battery: 0)?.statusValid, false)
      XCTAssertNil(table.state(battery: 0)?.status)

      try acpiBatteryMaintenanceControl(&acpi, battery: node, controlBits: 1).get()
      guard case .statusChanged(0, let restored) = table.notify(&acpi, node: node, value: 0x80)
      else { return XCTFail("restored status was treated as continuously valid") }
      XCTAssertEqual(restored, changed)
      XCTAssertEqual(table.state(battery: 0)?.statusValid, true)
    }
  }

  func testMaintenanceAndThresholdNotificationsKeepTheirDistinctMeanings() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryEventDevice()))
    let node = try batteryNode(&acpi)
    let status = try acpiBatteryStatus(&acpi, battery: node).get()
    let maintenance = try acpiBatteryMaintenanceData(&acpi, battery: node).get()
    try withBatteryEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, battery: 0, status: status, maintenance: maintenance,
          informationValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x82),
        .maintenanceUnchanged(battery: 0, data: maintenance))

      try acpiBatteryMaintenanceControl(&acpi, battery: node, controlBits: 1).get()
      guard case .maintenanceChanged(0, let changed) = table.notify(&acpi, node: node, value: 0x82)
      else { return XCTFail("the replacement maintenance data was not reported atomically") }
      XCTAssertEqual(changed.statusBits, 0x20)
      XCTAssertEqual(table.state(battery: 0)?.maintenance, changed)

      try acpiBatteryMaintenanceControl(&acpi, battery: node, controlBits: 2).get()
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x82),
        .maintenanceInvalidated(battery: 0, failure: .malformedBattery))
      XCTAssertEqual(table.state(battery: 0)?.maintenanceValid, false)
      XCTAssertNil(table.state(battery: 0)?.maintenance)

      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83), .powerThresholdCrossed(battery: 0))
      XCTAssertEqual(table.notify(&acpi, node: node, value: 0x84), .unsupportedNotify(0x84))
      XCTAssertEqual(table.notify(&acpi, node: acpi.root, value: 0x80), .unboundNode)
    }
  }

  func testInformationNotificationInvalidatesUntilReplacementCommit() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryEventDevice()))
    let node = try batteryNode(&acpi)
    try withBatteryEventTable(1) { table in
      XCTAssertTrue(
        table.bind(node: node, battery: 0, status: nil, maintenance: nil, informationValid: true))
      XCTAssertEqual(table.notify(&acpi, node: node, value: 0x81), .informationChanged(battery: 0))
      XCTAssertEqual(table.state(battery: 0)?.informationValid, false)

      let row = UnsafeMutableBufferPointer<AcpiBatteryInformation>.allocate(capacity: 1)
      let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 128)
      defer {
        row.deallocate()
        bytes.deallocate()
      }
      let replacement = try acpiEvaluateBatteryInformation(
        &acpi, battery: node, row: row, stringBytes: bytes).get()
      XCTAssertNotNil(replacement.information)
      XCTAssertTrue(table.commitInformation(battery: 0))
      XCTAssertEqual(table.state(battery: 0)?.informationValid, true)
    }
  }

  func testDuplicateRoutesAreRefusedAndUnbindRemovesExactlyOneBattery() throws {
    var acpi = loaded(wakeDefinitionBlock(batteryEventDevice()))
    let node = try batteryNode(&acpi)
    try withBatteryEventTable(2) { table in
      XCTAssertTrue(
        table.bind(node: node, battery: 0, status: nil, maintenance: nil, informationValid: true))
      XCTAssertFalse(
        table.bind(node: node, battery: 1, status: nil, maintenance: nil, informationValid: true))
      XCTAssertFalse(
        table.bind(
          node: AcpiNodeID(index: node.index + 1, generation: node.generation), battery: 0,
          status: nil, maintenance: nil, informationValid: true))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.binding(node: node)?.battery, 0)
      XCTAssertEqual(table.binding(battery: 0)?.node, node)
      XCTAssertTrue(table.unbind(battery: 0))
      XCTAssertNil(table.binding(node: node))
      XCTAssertNil(table.state(battery: 0))
      XCTAssertFalse(table.unbind(battery: 0))
      XCTAssertEqual(table.count, 0)
    }
  }

  /// Event dispatch is notifier-path lookup work. The fixed node hash keeps
  /// lookup level as battery count grows; scanning rows or empty capacity
  /// diverges.
  func testBatteryEventLookupCostDoesNotGrowWithCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      try withBatteryEventTable(count) { table in
        var targets: [AcpiNodeID] = []
        for index in 0..<count {
          let node = AcpiNodeID(index: Int32(index + 1), generation: 1)
          targets.append(node)
          XCTAssertTrue(
            table.bind(
              node: node, battery: UInt32(index), status: nil, maintenance: nil,
              informationValid: true))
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
    print("ACPI battery event lookup: \(small) ns at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }
}
