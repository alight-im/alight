import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func decodeAggregators(
  _ acpi: inout Firmware, capacity: Int = 4
) -> Result<[AcpiProcessorAggregator], AcpiProcessorAggregatorFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiProcessorAggregator>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiProcessorAggregators(&acpi, aggregators: rows).map { Array(rows[0..<$0]) }
}

private func utilizationMethod(revision: UInt32 = 1, count: UInt32 = 2) -> [UInt8] {
  wakeMethod0("_PUR", returning: wakePackage([wakeInteger(revision), wakeInteger(count)]))
}

private func aggregatorDevice(
  _ name: String, count: UInt32 = 2, includeRequest: Bool = true, includeStatus: Bool = true
) -> [UInt8] {
  var body = wakeName("_HID", wakeString("ACPI000C"))
  if includeRequest { body += utilizationMethod(count: count) }
  if includeStatus {
    body += wakeName("OST0", wakeInteger(0xffff))
    body += wakeName("OST1", wakeInteger(0xffff))
    body += wakeName("OST2", wakeInteger(0xffff))
    body += wakeMethod(
      "_OST", argumentCount: 3,
      body: wakeStoreArgument(0, to: "OST0") + wakeStoreArgument(1, to: "OST1")
        + wakeStoreArgument(2, to: "OST2"))
  }
  return wakeDevice(name, body)
}

final class AcpiProcessorAggregatorTests: XCTestCase {
  private func lookup(_ acpi: inout Firmware, _ path: String) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array(path.utf8)))
  }

  private func integerObject(_ acpi: inout Firmware, _ path: String) -> UInt64? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.integer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value
  }

  func testScanPreservesNamespaceOrderAndObjectPresence() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        aggregatorDevice("AGG0", includeRequest: false)
          + wakeDevice("XDEV", wakeName("_HID", wakeString("PNP0C0B")))
          + aggregatorDevice("AGG1")))
    let rows = try decodeAggregators(&acpi).get()
    XCTAssertEqual(rows.count, 2)
    XCTAssertFalse(rows[0].hasUtilizationRequest)
    XCTAssertTrue(rows[1].hasUtilizationRequest)
    XCTAssertEqual(rows[0].node, try lookup(&acpi, "\\_SB.AGG0"))
    XCTAssertEqual(rows[1].node, try lookup(&acpi, "\\_SB.AGG1"))
    XCTAssertEqual(decodeAggregators(&acpi, capacity: 1).failure, .capacity)
  }

  func testUtilizationRequestDecodesExactCount() throws {
    var acpi = loaded(wakeDefinitionBlock(aggregatorDevice("AGG0", count: 3)))
    let node = try lookup(&acpi, "\\_SB.AGG0")
    XCTAssertEqual(try acpiProcessorUtilizationRequest(&acpi, aggregator: node).get(), 3)
  }

  func testUtilizationRequestZeroIsValidEvidence() throws {
    var acpi = loaded(wakeDefinitionBlock(aggregatorDevice("AGG0", count: 0)))
    let node = try lookup(&acpi, "\\_SB.AGG0")
    XCTAssertEqual(try acpiProcessorUtilizationRequest(&acpi, aggregator: node).get(), 0)
  }

  func testUtilizationRequestRefusesMalformedAndAbsent() throws {
    var absent = loaded(wakeDefinitionBlock(aggregatorDevice("AGG0", includeRequest: false)))
    let absentNode = try lookup(&absent, "\\_SB.AGG0")
    XCTAssertEqual(acpiProcessorUtilizationRequest(&absent, aggregator: absentNode).failure, .absent)

    for revision in [UInt32(0), UInt32(2)] {
      var acpi = loaded(
        wakeDefinitionBlock(
          wakeDevice(
            "AGG0",
            wakeName("_HID", wakeString("ACPI000C")) + utilizationMethod(revision: revision))))
      let node = try lookup(&acpi, "\\_SB.AGG0")
      XCTAssertEqual(
        acpiProcessorUtilizationRequest(&acpi, aggregator: node).failure, .malformedAggregator,
        "revision \(revision)")
    }
  }

  func testIdleStatusPassesExactArguments() throws {
    var acpi = loaded(wakeDefinitionBlock(aggregatorDevice("AGG0")))
    let node = try lookup(&acpi, "\\_SB.AGG0")
    let outcome = try acpiInvokeProcessorIdleStatus(
      &acpi, aggregator: node, status: .success, idledProcessors: 2
    ).get()
    XCTAssertEqual(outcome, .invoked)
    XCTAssertEqual(integerObject(&acpi, "\\_SB.AGG0.OST0"), 0x80)
    XCTAssertEqual(integerObject(&acpi, "\\_SB.AGG0.OST1"), 0)
    // Arg2 is a four-byte buffer holding the little-endian idled count; the
    // Store converts it into the integer-typed name in AML's little-endian
    // order, so 2 is exactly the encoding [2, 0, 0, 0].
    XCTAssertEqual(integerObject(&acpi, "\\_SB.AGG0.OST2"), 2)
  }

  func testIdleStatusAbsentAndMalformedShapes() throws {
    var acpi = loaded(wakeDefinitionBlock(aggregatorDevice("AGG0", includeStatus: false)))
    let node = try lookup(&acpi, "\\_SB.AGG0")
    XCTAssertEqual(
      try acpiInvokeProcessorIdleStatus(&acpi, aggregator: node, status: .noAction,
        idledProcessors: 0).get(),
      .absent)

    var wrongCount = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "AGG0",
          wakeName("_HID", wakeString("ACPI000C")) + utilizationMethod()
            + wakeMethod("_OST", argumentCount: 2, body: []))))
    let wrongNode = try lookup(&wrongCount, "\\_SB.AGG0")
    XCTAssertEqual(
      acpiInvokeProcessorIdleStatus(
        &wrongCount, aggregator: wrongNode, status: .success, idledProcessors: 1
      ).failure, .malformedAggregator)

    var returning = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "AGG0",
          wakeName("_HID", wakeString("ACPI000C")) + utilizationMethod()
            + wakeMethod("_OST", argumentCount: 3, body: wakeReturn(wakeInteger(0))))))
    let returningNode = try lookup(&returning, "\\_SB.AGG0")
    XCTAssertEqual(
      acpiInvokeProcessorIdleStatus(
        &returning, aggregator: returningNode, status: .success, idledProcessors: 1
      ).failure, .malformedAggregator)
  }

  func testNotifyArithmeticIsExact() {
    XCTAssertEqual(acpiProcessorAggregatorNotify(value: 0x80), .utilizationRequest)
    XCTAssertEqual(acpiProcessorAggregatorNotify(value: 0x81), .unsupported(0x81))
  }
}
