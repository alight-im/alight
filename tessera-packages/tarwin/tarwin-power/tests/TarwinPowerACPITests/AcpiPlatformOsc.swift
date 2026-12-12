import TarwinFirmware
import XCTest

@testable import TarwinPowerACPI

private func platformBuffer(_ bytes: [UInt8]) -> [UInt8] {
  [0x11] + wakePackageLength(wakeInteger(UInt32(bytes.count)) + bytes)
}

private func platformDwords(_ first: UInt32, _ second: UInt32) -> [UInt8] {
  [first, second].flatMap { value in
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }
}

final class AcpiPlatformOscTests: XCTestCase {
  private func objectInteger(_ acpi: inout Firmware, _ path: String) -> UInt64? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.integer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value
  }

  private func objectBuffer(_ acpi: inout Firmware, _ path: String) -> [UInt8]? {
    guard let node = acpi.lookup(Array(path.utf8)),
      case .success(.buffer(let value)) = acpi.evaluate(node)
    else { return nil }
    return value.bytes
  }

  private func systemBus(_ acpi: inout Firmware) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array("\\_SB".utf8)))
  }

  private func platformBlock(
    status: UInt32 = 0, returnedSupport: UInt32, fullSupport: UInt32? = nil,
    convergedStatus: UInt32 = 0, convergedSupport: UInt32? = nil,
    controlStatus: UInt32? = nil, controlSupport: UInt32? = nil,
    malformedAnswer: Bool = false
  ) -> [UInt8] {
    var objects = wakeName("OUID", platformBuffer([UInt8](repeating: 0, count: 16)))
    objects += wakeName("OREV", wakeInteger(0xaaaa_0001))
    objects += wakeName("OCNT", wakeInteger(0xaaaa_0002))
    objects += wakeName("OCAP", platformBuffer([UInt8](repeating: 0, count: 8)))
    objects += wakeName("OCNX", wakeInteger(0))
    let queryAnswer = malformedAnswer
      ? wakeInteger(1) : platformBuffer(platformDwords(status, returnedSupport))
    let controlAnswer = malformedAnswer
      ? wakeInteger(1)
      : platformBuffer(platformDwords(controlStatus ?? status, controlSupport ?? returnedSupport))
    let convergedAnswer = malformedAnswer
      ? wakeInteger(1)
      : platformBuffer(platformDwords(convergedStatus, convergedSupport ?? returnedSupport))
    // AML `Add(OCNX, One, OCNX)`, then preserve every argument. DWORD fields
    // over Arg3 distinguish control (`query` clear), the original offer and
    // a reduced query offer. The reduced query gets the converged answer, so
    // the test proves negotiation really queried again with firmware's mask
    // rather than merely counting invocations.
    let increment = [0x72] + Array("OCNX".utf8) + [0x01] + Array("OCNX".utf8)
    let fields = [0x8a, 0x6b] + wakeInteger(0) + Array("QDWD".utf8)
      + [0x8a, 0x6b] + wakeInteger(4) + Array("SDWD".utf8)
    let controlPredicate = [0x93] + Array("QDWD".utf8) + wakeInteger(0)
    let fullPredicate = [0x93] + Array("SDWD".utf8)
      + wakeInteger(fullSupport ?? returnedSupport)
    let reduced = [0xa0] + wakePackageLength(fullPredicate + wakeReturn(queryAnswer))
      + [0xa1] + wakePackageLength(wakeReturn(convergedAnswer))
    let conditional = [0xa0] + wakePackageLength(controlPredicate + wakeReturn(controlAnswer))
      + [0xa1] + wakePackageLength(reduced)
    objects += wakeMethod(
      "_OSC", argumentCount: 4,
      body: increment + wakeStoreArgument(0, to: "OUID")
        + wakeStoreArgument(1, to: "OREV") + wakeStoreArgument(2, to: "OCNT")
        + wakeStoreArgument(3, to: "OCAP") + fields + conditional)
    return wakeDefinitionBlock(objects)
  }

  private func powerSupport() -> AcpiPlatformOscSupport {
    AcpiPlatformOscSupport.collaborativePerformance2
      .union(.flexibleCollaborativeRegisters)
      .union(.fastThermalSampling)
      .union(.batteryChargeLimiting)
  }

  func testInvocationSendsExactUuidRevisionCountAndCapabilities() throws {
    let support = powerSupport()
    var acpi = loaded(platformBlock(returnedSupport: support.bits))
    let answer = try acpiPlatformOsc(
      &acpi, systemBus: systemBus(&acpi), query: true, support: support).get()

    XCTAssertEqual(answer.statusBits, 0)
    XCTAssertEqual(answer.returnedSupportBits, support.bits)
    XCTAssertEqual(
      objectBuffer(&acpi, "\\_SB.OUID"),
      [0x6e, 0xb0, 0x11, 0x08, 0x27, 0x4a, 0xf9, 0x44,
        0x8d, 0x60, 0x3c, 0xbb, 0xc2, 0x2e, 0x7b, 0x48])
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OREV"), 1)
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNT"), 2)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.OCAP"), [1, 0, 0, 0, 0x40, 0x42, 0x08, 0])
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 1)
  }

  func testNegotiationQueriesThenControlsOnlyTheAcknowledgedIntersection() throws {
    let support = powerSupport()
    let acknowledged = AcpiPlatformOscSupport.collaborativePerformance2
      .union(.flexibleCollaborativeRegisters)
    var acpi = loaded(platformBlock(
      status: 0x10, returnedSupport: acknowledged.bits, fullSupport: support.bits,
      controlStatus: 0, controlSupport: acknowledged.bits))

    let negotiation = try acpiPlatformOscNegotiate(
      &acpi, systemBus: systemBus(&acpi), support: support).get()

    XCTAssertEqual(negotiation.granted, acknowledged)
    XCTAssertEqual(negotiation.queries.count, 2)
    XCTAssertTrue(negotiation.queries[0].capabilitiesMasked)
    XCTAssertEqual(negotiation.control?.returnedSupportBits, acknowledged.bits)
    XCTAssertFalse(negotiation.granted.contains(.fastThermalSampling))
    XCTAssertFalse(negotiation.granted.contains(.batteryChargeLimiting))
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 3)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.OCAP"), [0, 0, 0, 0, 0x40, 0x40, 0, 0])
  }

  func testNegotiationStopsAfterAnUnprocessedOrEmptyQuery() throws {
    for status in [UInt32(2), 4, 8] {
      var acpi = loaded(platformBlock(status: status, returnedSupport: powerSupport().bits))
      let negotiation = try acpiPlatformOscNegotiate(
        &acpi, systemBus: systemBus(&acpi), support: powerSupport()).get()
      XCTAssertEqual(negotiation.queries.map(\.statusBits), [status])
      XCTAssertNil(negotiation.control)
      XCTAssertTrue(negotiation.granted.isEmpty)
      XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 1)
    }

    var unsupported = loaded(platformBlock(returnedSupport: 0))
    let empty = try acpiPlatformOscNegotiate(
      &unsupported, systemBus: systemBus(&unsupported), support: powerSupport()).get()
    XCTAssertNil(empty.control)
    XCTAssertTrue(empty.granted.isEmpty)
    XCTAssertEqual(objectInteger(&unsupported, "\\_SB.OCNX"), 1)
  }

  func testControlFailureIsFailClosedAndMalformedAnswersAreRefused() throws {
    var failed = loaded(platformBlock(
      status: 0, returnedSupport: powerSupport().bits,
      controlStatus: 2, controlSupport: powerSupport().bits))
    let refused = try acpiPlatformOscNegotiate(
      &failed, systemBus: systemBus(&failed), support: powerSupport()).get()
    XCTAssertEqual(refused.control?.statusBits, 2)
    XCTAssertTrue(refused.granted.isEmpty)
    XCTAssertEqual(objectInteger(&failed, "\\_SB.OCNX"), 2)

    var wrongShape = loaded(platformBlock(returnedSupport: 0, malformedAnswer: true))
    XCTAssertEqual(
      acpiPlatformOsc(
        &wrongShape, systemBus: try systemBus(&wrongShape), query: true,
        support: powerSupport()).failure,
      .malformed)

    var reservedStatus = loaded(platformBlock(status: 0x20, returnedSupport: 0))
    XCTAssertEqual(
      acpiPlatformOsc(
        &reservedStatus, systemBus: try systemBus(&reservedStatus), query: true,
        support: powerSupport()).failure,
      .malformed)

    var reservedSupport = loaded(platformBlock(returnedSupport: 1 << 23))
    XCTAssertEqual(
      acpiPlatformOsc(
        &reservedSupport, systemBus: try systemBus(&reservedSupport), query: true,
        support: powerSupport()).failure,
      .malformed)
  }

  func testNegotiationStatePreservesGrantedControlAcrossRenegotiation() throws {
    let support = powerSupport()
    let initiallyAcknowledged = AcpiPlatformOscSupport.collaborativePerformance2
      .union(.flexibleCollaborativeRegisters)
    let firmwareAcknowledgement = initiallyAcknowledged.union(.ghesAssist)
    var acpi = loaded(platformBlock(
      status: 0x10, returnedSupport: firmwareAcknowledgement.bits,
      fullSupport: support.bits, controlStatus: 0,
      controlSupport: firmwareAcknowledgement.bits))
    var sequence = AcpiPlatformOscNegotiationState()

    let first = try sequence.negotiate(
      &acpi, systemBus: systemBus(&acpi), support: support).get()
    XCTAssertEqual(first.granted, initiallyAcknowledged)
    XCTAssertEqual(sequence.grantedControl, initiallyAcknowledged)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.OCAP"), [0, 0, 0, 0, 0x40, 0x40, 0, 0])

    let second = try sequence.negotiate(
      &acpi, systemBus: systemBus(&acpi), support: .ghesAssist).get()
    XCTAssertEqual(second.granted, firmwareAcknowledgement)
    XCTAssertEqual(sequence.grantedControl, firmwareAcknowledgement)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.OCAP"), [0, 0, 0, 0, 0x40, 0xc0, 0, 0])
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 5)

    let resumed = try sequence.negotiate(
      &acpi, systemBus: systemBus(&acpi), support: AcpiPlatformOscSupport(bits: 0)).get()
    XCTAssertEqual(resumed.granted, firmwareAcknowledgement)
    XCTAssertEqual(objectBuffer(&acpi, "\\_SB.OCAP"), [0, 0, 0, 0, 0x40, 0xc0, 0, 0])
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 7)
  }

  func testNotifyEightIsTheOnlyRenegotiationEvent() {
    XCTAssertEqual(acpiPlatformOscNotification(8), .renegotiate)
    XCTAssertEqual(acpiPlatformOscNotification(0x80), .unsupported(0x80))
  }

  func testAbsentSystemBusMethodFailsClosed() throws {
    var absent = loaded(wakeDefinitionBlock([]))
    XCTAssertEqual(
      acpiPlatformOsc(
        &absent, systemBus: try systemBus(&absent), query: true, support: powerSupport()).failure,
      .absent)
  }

  func testReservedAndEmptyInputNeverReachFirmware() throws {
    var acpi = loaded(platformBlock(returnedSupport: 0xffff))
    for support in [
      AcpiPlatformOscSupport(bits: 0),
      AcpiPlatformOscSupport(bits: 1 << 23),
      AcpiPlatformOscSupport(bits: 1 << 24),
      AcpiPlatformOscSupport(bits: 0x8000_0000),
    ] {
      XCTAssertEqual(
        acpiPlatformOsc(&acpi, systemBus: try systemBus(&acpi), query: true, support: support)
          .failure,
        .invalidInput)
    }
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 0)

    _ = try acpiPlatformOsc(
      &acpi, systemBus: systemBus(&acpi), query: true,
      support: .assigned).get()
    XCTAssertEqual(objectInteger(&acpi, "\\_SB.OCNX"), 1)
  }
}
