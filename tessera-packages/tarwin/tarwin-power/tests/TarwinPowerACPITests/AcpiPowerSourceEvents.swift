import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func powerSourceEventInformation(
  state: UInt32, output: UInt32, input: UInt32,
  model: String, serial: String, oem: String
) -> [UInt8] {
  wakePackage([
    wakeInteger(state), wakeInteger(output), wakeInteger(input), wakeString(model),
    wakeString(serial), wakeString(oem),
  ])
}

private func powerSourceEventIfChange(_ value: UInt8, body: [UInt8]) -> [UInt8] {
  // If (LEqual(PCHG, value)) { body }
  [0xa0] + wakePackageLength([0x93] + Array("PCHG".utf8) + wakeInteger(UInt32(value)) + body)
}

private func powerSourceEventMethod(
  _ name: String, initial: [UInt8], changed: [UInt8], malformed: [UInt8]
) -> [UInt8] {
  var body = powerSourceEventIfChange(1, body: wakeReturn(changed))
  body += powerSourceEventIfChange(2, body: wakeReturn(malformed))
  body += wakeReturn(initial)
  return [0x14] + wakePackageLength(Array(name.utf8) + [0] + body)
}

private func powerSourceEventDevice() -> [UInt8] {
  let initialInformation = powerSourceEventInformation(
    state: 1, output: 180_000, input: 230_000,
    model: "PSU-180", serial: "PS-44", oem: "Tarwin")
  let changedInformation = powerSourceEventInformation(
    state: 2, output: 120_000, input: 200_000,
    model: "PSU-120", serial: "PS-45", oem: "Changed")
  let initialStatus = wakePackage([
    wakeInteger(1), wakeInteger(0), wakeInteger(180_000),
  ])
  let changedStatus = wakePackage([
    wakeInteger(1), wakeInteger(0), wakeInteger(120_000),
  ])
  return wakeDevice(
    "PSU0",
    wakeName("PCHG", wakeInteger(0))
      + powerSourceEventMethod(
        "_PIF", initial: initialInformation, changed: changedInformation,
        malformed: wakeInteger(4))
      + powerSourceEventMethod(
        "_PSR", initial: wakeInteger(1), changed: wakeInteger(0), malformed: wakeString("bad"))
      + powerSourceEventMethod(
        "_PCS", initial: initialStatus, changed: changedStatus, malformed: wakeString("bad"))
      + wakeName("_PCL", wakeString("topology is not information replacement"))
      + wakeMethod(
        "_PST", argumentCount: 3,
        body: wakeStoreArgument(2, to: "PCHG") + wakeReturn(wakeInteger(0))))
}

private func mutatePowerSourceFixture(
  _ acpi: inout Firmware, node: AcpiNodeID, to value: UInt32
) throws {
  XCTAssertEqual(
    try acpiPowerSourceSetStatusThreshold(
      &acpi, powerSource: node, threshold: .currentOutputPower, value: value,
      maximumOutputMilliwatts: nil
    ).get(), 0)
}

private func withPowerSourceEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiPowerSourceEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiPowerSourceEventSlot](repeating: AcpiPowerSourceEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var sourceBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try sourceBuckets.withUnsafeMutableBufferPointer { sourceBuffer in
        var table = AcpiPowerSourceEventTable(
          slots: slotBuffer, nodeBuckets: nodeBuffer, sourceBuckets: sourceBuffer)!
        return try body(&table)
      }
    }
  }
}

final class AcpiPowerSourceEventTests: XCTestCase {
  private func powerSourceNode(_ acpi: inout Firmware) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array("\\_SB.PSU0".utf8)))
  }

  private func evaluateInformation(
    _ acpi: inout Firmware, node: AcpiNodeID, byteCapacity: Int = 128
  ) -> Result<(AcpiPowerSourceInformation?, [UInt8], Int), AcpiPowerSourceFailure> {
    let row = UnsafeMutableBufferPointer<AcpiPowerSourceInformation>.allocate(capacity: 1)
    let bytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: byteCapacity)
    defer {
      row.deallocate()
      bytes.deallocate()
    }
    return acpiEvaluatePowerSourceInformation(
      &acpi, powerSource: node, row: row, stringBytes: bytes
    ).map {
      ($0.information, Array(bytes[0..<$0.stringByteCount]), $0.stringByteCount)
    }
  }

  func testInformationReevaluationUsesBootValidationAndFlatScratchStrings() throws {
    var acpi = loaded(wakeDefinitionBlock(powerSourceEventDevice()))
    let node = try powerSourceNode(&acpi)

    let initial = try evaluateInformation(&acpi, node: node).get()
    let information = try XCTUnwrap(initial.0)
    XCTAssertEqual(information.stateBits, 1)
    XCTAssertTrue(information.redundant)
    XCTAssertFalse(information.sharedAcrossMachines)
    XCTAssertEqual(information.maximumOutputMilliwatts, 180_000)
    XCTAssertEqual(information.maximumInputMilliwatts, 230_000)
    XCTAssertEqual(
      String(decoding: initial.1[information.modelStart..<information.modelStart + information.modelCount], as: UTF8.self),
      "PSU-180")
    XCTAssertEqual(
      String(decoding: initial.1[information.serialStart..<information.serialStart + information.serialCount], as: UTF8.self),
      "PS-44")
    XCTAssertEqual(
      String(decoding: initial.1[information.oemStart..<information.oemStart + information.oemCount], as: UTF8.self),
      "Tarwin")

    try mutatePowerSourceFixture(&acpi, node: node, to: 1)
    let changed = try evaluateInformation(&acpi, node: node).get()
    let replacement = try XCTUnwrap(changed.0)
    XCTAssertEqual(replacement.stateBits, 2)
    XCTAssertFalse(replacement.redundant)
    XCTAssertTrue(replacement.sharedAcrossMachines)
    XCTAssertEqual(replacement.maximumOutputMilliwatts, 120_000)
    XCTAssertEqual(replacement.maximumInputMilliwatts, 200_000)
    XCTAssertEqual(
      String(decoding: changed.1[replacement.modelStart..<replacement.modelStart + replacement.modelCount], as: UTF8.self),
      "PSU-120")
    XCTAssertEqual(
      String(decoding: changed.1[replacement.oemStart..<replacement.oemStart + replacement.oemCount], as: UTF8.self),
      "Changed")

    try mutatePowerSourceFixture(&acpi, node: node, to: 2)
    XCTAssertEqual(evaluateInformation(&acpi, node: node).failure, .malformedPowerSource)
    try mutatePowerSourceFixture(&acpi, node: node, to: 1)
    XCTAssertEqual(evaluateInformation(&acpi, node: node, byteCapacity: 2).failure, .capacity)
  }

  func testOnlineAndCurrentOutputNotificationsReplaceExactlyAndInvalidate() throws {
    var acpi = loaded(wakeDefinitionBlock(powerSourceEventDevice()))
    let node = try powerSourceNode(&acpi)
    try withPowerSourceEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, source: 0, online: true, currentOutputMilliwatts: 180_000,
          informationValid: true))

      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80), .onlineUnchanged(source: 0, online: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83),
        .currentOutputUnchanged(source: 0, output: 180_000))

      try mutatePowerSourceFixture(&acpi, node: node, to: 1)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80), .onlineChanged(source: 0, online: false))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83),
        .currentOutputChanged(source: 0, output: 120_000))
      XCTAssertEqual(table.state(source: 0)?.onlineValid, true)
      XCTAssertEqual(table.state(source: 0)?.online, false)
      XCTAssertEqual(table.state(source: 0)?.currentOutputMilliwatts, 120_000)

      try mutatePowerSourceFixture(&acpi, node: node, to: 2)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80),
        .onlineInvalidated(source: 0, failure: .malformedPowerSource))
      XCTAssertEqual(table.state(source: 0)?.onlineValid, false)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83),
        .currentOutputInvalidated(source: 0, failure: .malformedPowerSource))
      XCTAssertEqual(table.state(source: 0)?.currentOutputValid, false)
      XCTAssertNil(table.state(source: 0)?.currentOutputMilliwatts)

      try mutatePowerSourceFixture(&acpi, node: node, to: 0)
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x80), .onlineChanged(source: 0, online: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0x83),
        .currentOutputChanged(source: 0, output: 180_000))
      XCTAssertEqual(table.state(source: 0)?.onlineValid, true)
      XCTAssertEqual(table.state(source: 0)?.currentOutputValid, true)
    }
  }

  func testInformationNotificationInvalidatesUntilReplacementCommit() throws {
    var acpi = loaded(wakeDefinitionBlock(powerSourceEventDevice()))
    let node = try powerSourceNode(&acpi)
    try withPowerSourceEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: node, source: 0, online: nil, currentOutputMilliwatts: nil,
          informationValid: true))
      XCTAssertEqual(
        table.notify(&acpi, node: node, value: 0), .informationChanged(source: 0))
      XCTAssertEqual(table.state(source: 0)?.informationValid, false)

      let replacement = try evaluateInformation(&acpi, node: node).get()
      XCTAssertNotNil(replacement.0)
      XCTAssertTrue(table.commitInformation(source: 0))
      XCTAssertEqual(table.state(source: 0)?.informationValid, true)
      XCTAssertEqual(table.notify(&acpi, node: node, value: 0x81), .unsupportedNotify(0x81))
      XCTAssertEqual(table.notify(&acpi, node: acpi.root, value: 0), .unboundNode)
    }
  }

  func testDuplicateRoutesAreRefusedAndUnbindRemovesExactlyOneSource() throws {
    var acpi = loaded(wakeDefinitionBlock(powerSourceEventDevice()))
    let node = try powerSourceNode(&acpi)
    try withPowerSourceEventTable(2) { table in
      XCTAssertTrue(
        table.bind(
          node: node, source: 0, online: nil, currentOutputMilliwatts: nil,
          informationValid: true))
      XCTAssertFalse(
        table.bind(
          node: node, source: 1, online: nil, currentOutputMilliwatts: nil,
          informationValid: true))
      XCTAssertFalse(
        table.bind(
          node: AcpiNodeID(index: node.index + 1, generation: node.generation), source: 0,
          online: nil, currentOutputMilliwatts: nil, informationValid: true))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.binding(node: node)?.source, 0)
      XCTAssertEqual(table.binding(source: 0)?.node, node)
      XCTAssertTrue(table.unbind(source: 0))
      XCTAssertNil(table.binding(node: node))
      XCTAssertNil(table.state(source: 0))
      XCTAssertFalse(table.unbind(source: 0))
      XCTAssertEqual(table.count, 0)
    }
  }

  /// Event dispatch is notifier-path lookup work. The fixed node hash keeps
  /// lookup level as power-source count grows; scanning rows or empty
  /// capacity diverges.
  func testPowerSourceEventLookupCostDoesNotGrowWithCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      try withPowerSourceEventTable(count) { table in
        var targets: [AcpiNodeID] = []
        for index in 0..<count {
          let node = AcpiNodeID(index: Int32(index + 1), generation: 1)
          targets.append(node)
          XCTAssertTrue(
            table.bind(
              node: node, source: UInt32(index), online: nil,
              currentOutputMilliwatts: nil, informationValid: true))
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
    print("ACPI power-source event lookup: \(small) ns at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }
}
