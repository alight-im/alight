import TarwinFirmware
import TarwinPowerACPI
import XCTest

private struct DecodedFans {
  var counts: AcpiFanTables
  var fans: [AcpiFan]
  var states: [AcpiFanPerformanceState]

  func states(of fan: AcpiFan) -> [AcpiFanPerformanceState] {
    Array(states[fan.stateStart..<(fan.stateStart + fan.stateCount)])
  }
}

private func decodeFans(
  _ acpi: inout Firmware, fanCapacity: Int = 8, stateCapacity: Int = 32
) -> Result<DecodedFans, AcpiFanFailure> {
  let fans = UnsafeMutableBufferPointer<AcpiFan>.allocate(capacity: fanCapacity)
  let states = UnsafeMutableBufferPointer<AcpiFanPerformanceState>.allocate(capacity: stateCapacity)
  defer {
    fans.deallocate()
    states.deallocate()
  }
  return acpiFans(&acpi, fans: fans, states: states).map {
    DecodedFans(
      counts: $0, fans: Array(fans[0..<$0.fanCount]), states: Array(states[0..<$0.stateCount]))
  }
}

private func fanInformation(
  revision: UInt32 = 0, fine: UInt32 = 1, step: UInt32 = 5, lowSpeed: UInt32 = 1
) -> [UInt8] {
  wakeName(
    "_FIF",
    wakePackage([
      wakeInteger(revision), wakeInteger(fine), wakeInteger(step), wakeInteger(lowSpeed),
    ]))
}

private func fanState(
  control: UInt32, tripPoint: UInt32, speed: UInt32 = 2_400,
  noise: UInt32 = 283, power: UInt32 = 500
) -> [UInt8] {
  wakePackage([
    wakeInteger(control), wakeInteger(tripPoint), wakeInteger(speed), wakeInteger(noise),
    wakeInteger(power),
  ])
}

private func fanPerformanceStates(revision: UInt32 = 0, _ states: [[UInt8]]) -> [UInt8] {
  wakeName("_FPS", wakePackage([wakeInteger(revision)] + states))
}

private func fanObjects(
  information: [UInt8]? = nil, states: [UInt8]? = nil, includeSetLevel: Bool = true,
  includeStatus: Bool = true, control: UInt32 = 42, speed: UInt32 = 2_100
) -> [UInt8] {
  var body = information ?? fanInformation()
  body += states ?? fanPerformanceStates(0, [
    fanState(control: 0, tripPoint: AcpiFanPerformanceState.noTripPoint, speed: 0, noise: 0,
      power: 0),
    fanState(control: 55, tripPoint: 0),
    fanState(control: 100, tripPoint: 1, speed: 4_800, noise: 0xffff_ffff,
      power: 0xffff_ffff),
  ])
  if includeSetLevel {
    body += wakeName("LEVL", wakeInteger(0xffff))
    body += wakeMethod(
      "_FSL", argumentCount: 1, body: wakeStoreArgument(0, to: "LEVL"))
  }
  if includeStatus {
    body += wakeMethod0(
      "_FST",
      returning: wakePackage([wakeInteger(0), wakeInteger(control), wakeInteger(speed)]))
  }
  return body
}

private func fanDevice(_ name: String, _ body: [UInt8]) -> [UInt8] {
  wakeDevice(name, wakeName("_HID", wakeString("PNP0C0B")) + body)
}

final class AcpiFanTests: XCTestCase {
  private func lookup(_ acpi: inout Firmware, _ path: String) throws -> AcpiNodeID {
    try XCTUnwrap(acpi.lookup(Array(path.utf8)))
  }

  func testAdvancedFanDecodesExactEvidenceInListOrder() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", fanObjects())))
    let decoded = try decodeFans(&acpi).get()
    XCTAssertEqual(decoded.counts, AcpiFanTables(fanCount: 1, stateCount: 3))
    let fan = decoded.fans[0]
    XCTAssertEqual(fan.node, try lookup(&acpi, "\\_SB.FAN0"))
    XCTAssertEqual(fan.support, .advanced)
    XCTAssertTrue(fan.fineGrainControl)
    XCTAssertEqual(fan.stepSize, 5)
    XCTAssertTrue(fan.lowSpeedNotification)
    XCTAssertEqual(fan.stateStart, 0)
    XCTAssertEqual(fan.stateCount, 3)
    let states = decoded.states(of: fan)
    XCTAssertEqual(states[0].control, 0)
    XCTAssertEqual(states[0].tripPoint, AcpiFanPerformanceState.noTripPoint)
    XCTAssertEqual(states[1], AcpiFanPerformanceState(
      control: 55, tripPoint: 0, speed: 2_400, noiseLevel: 283, power: 500))
    XCTAssertEqual(states[2].control, 100)
    XCTAssertEqual(states[2].tripPoint, 1)
    XCTAssertEqual(states[2].noiseLevel, AcpiFanPerformanceState.unpopulated)
    XCTAssertEqual(states[2].power, AcpiFanPerformanceState.unpopulated)
  }

  func testSimpleFanCarriesNoConsumedEvidence() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", [])))
    let decoded = try decodeFans(&acpi).get()
    XCTAssertEqual(decoded.fans.count, 1)
    XCTAssertEqual(decoded.fans[0].support, .simple)
    XCTAssertFalse(decoded.fans[0].fineGrainControl)
    XCTAssertEqual(decoded.fans[0].stateCount, 0)
    XCTAssertEqual(decoded.counts.stateCount, 0)
  }

  func testPartialObjectSetFallsBackToSimpleControl() throws {
    for omit in 0..<4 {
      let body = fanObjects(
        information: omit == 0 ? [] : nil, states: omit == 1 ? [] : nil,
        includeSetLevel: omit != 2, includeStatus: omit != 3)
      var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", body)))
      let decoded = try decodeFans(&acpi).get()
      XCTAssertEqual(decoded.fans.count, 1, "omit \(omit)")
      XCTAssertEqual(decoded.fans[0].support, .simple, "omit \(omit)")
      XCTAssertEqual(decoded.counts.stateCount, 0, "omit \(omit)")
    }
  }

  func testNamespaceOrderAndNonFanDevices() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        fanDevice("FAN1", [])
          + wakeDevice("XDEV", wakeName("_HID", wakeString("PNP0C0C")))
          + fanDevice("FAN0", fanObjects())))
    let decoded = try decodeFans(&acpi).get()
    XCTAssertEqual(decoded.fans.count, 2)
    XCTAssertEqual(decoded.fans[0].support, .simple)
    XCTAssertEqual(decoded.fans[1].support, .advanced)
    XCTAssertEqual(decoded.fans[0].node, try lookup(&acpi, "\\_SB.FAN1"))
    XCTAssertEqual(decoded.fans[1].node, try lookup(&acpi, "\\_SB.FAN0"))
  }

  func testCapacityLeavesOutputUntouched() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", fanObjects()) + fanDevice("FAN1", [])))
    XCTAssertEqual(decodeFans(&acpi, fanCapacity: 1).failure, .capacity)
    XCTAssertEqual(decodeFans(&acpi, stateCapacity: 2).failure, .capacity)
  }

  func testMalformedEvidenceFailsClosed() throws {
    let cases: [[UInt8]] = [
      // Nonzero `_FIF` revision.
      fanObjects(information: fanInformation(revision: 1)),
      // Fine-grained control with a step size outside one through nine.
      fanObjects(information: fanInformation(step: 0)),
      fanObjects(information: fanInformation(step: 10)),
      // Nonzero `_FPS` revision.
      fanObjects(states: fanPerformanceStates(revision: 1, [fanState(control: 0, tripPoint: 0)])),
      // Two entries naming one active trip point.
      fanObjects(states: fanPerformanceStates(0, [
        fanState(control: 40, tripPoint: 2), fanState(control: 80, tripPoint: 2),
      ])),
      // A reserved trip-point value.
      fanObjects(states: fanPerformanceStates(0, [fanState(control: 40, tripPoint: 0x0a)])),
      // A fine-grained control percentage above 100.
      fanObjects(states: fanPerformanceStates(0, [fanState(control: 101, tripPoint: 0)])),
      // A performance state of the wrong cardinality.
      fanObjects(states: fanPerformanceStates(0, [
        wakePackage([wakeInteger(40), wakeInteger(0)]),
      ])),
    ]
    for (index, body) in cases.enumerated() {
      var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", body)))
      XCTAssertEqual(decodeFans(&acpi).failure, .malformedFan, "case \(index)")
    }
  }

  func testRepeatedNoTripPointStatesAreValidEvidence() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        fanDevice(
          "FAN0",
          fanObjects(states: fanPerformanceStates(0, [
            fanState(control: 0, tripPoint: AcpiFanPerformanceState.noTripPoint),
            fanState(control: 60, tripPoint: AcpiFanPerformanceState.noTripPoint),
          ])))))
    let decoded = try decodeFans(&acpi).get()
    XCTAssertEqual(decoded.counts.stateCount, 2)
  }

  func testWrongControlMethodShapeIsMalformed() throws {
    let wrongSetLevel = wakeDefinitionBlock(
      fanDevice(
        "FAN0",
        fanInformation() + fanPerformanceStates(0, [fanState(control: 0, tripPoint: 0)])
          + wakeMethod0("_FSL", returning: wakeInteger(0))
          + wakeMethod0(
            "_FST", returning: wakePackage([wakeInteger(0), wakeInteger(0), wakeInteger(0)]))))
    var acpi = loaded(wrongSetLevel)
    XCTAssertEqual(decodeFans(&acpi).failure, .malformedFan)
  }

  func testFanStatusDecodesExactDwords() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", fanObjects(control: 55, speed: 2_750))))
    let node = try lookup(&acpi, "\\_SB.FAN0")
    let status = try acpiFanStatus(&acpi, fan: node).get()
    XCTAssertEqual(status, AcpiFanStatus(control: 55, speed: 2_750))
  }

  func testFanStatusRefusesMalformedAndAbsent() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", [])))
    let simple = try lookup(&acpi, "\\_SB.FAN0")
    XCTAssertEqual(acpiFanStatus(&acpi, fan: simple).failure, .absent)

    var badRevision = loaded(
      wakeDefinitionBlock(
        fanDevice(
          "FAN0",
          fanInformation() + fanPerformanceStates(0, [fanState(control: 0, tripPoint: 0)])
            + wakeName("LEVL", wakeInteger(0))
            + wakeMethod("_FSL", argumentCount: 1, body: wakeStoreArgument(0, to: "LEVL"))
            + wakeMethod0(
              "_FST", returning: wakePackage([wakeInteger(1), wakeInteger(0), wakeInteger(0)])))))
    let badNode = try lookup(&badRevision, "\\_SB.FAN0")
    XCTAssertEqual(acpiFanStatus(&badRevision, fan: badNode).failure, .malformedFan)
  }

  func testSetLevelPassesExactArgumentAndValidatesInput() throws {
    var acpi = loaded(wakeDefinitionBlock(fanDevice("FAN0", fanObjects())))
    let node = try lookup(&acpi, "\\_SB.FAN0")
    try acpiInvokeFanSetLevel(&acpi, fan: node, level: 73, fineGrainControl: true).get()
    guard let levelObject = acpi.lookup(Array("\\_SB.FAN0.LEVL".utf8)),
      case .success(.integer(let written)) = acpi.evaluate(levelObject)
    else { return XCTFail("level object did not evaluate") }
    XCTAssertEqual(written, 73)
    XCTAssertEqual(
      acpiInvokeFanSetLevel(&acpi, fan: node, level: 101, fineGrainControl: true).failure,
      .invalidInput)
    // Without fine-grained control the level is an opaque control value.
    try acpiInvokeFanSetLevel(&acpi, fan: node, level: 0xaaaa_0000, fineGrainControl: false).get()
    if case .success(.integer(let opaque)) = acpi.evaluate(levelObject) {
      XCTAssertEqual(opaque, 0xaaaa_0000)
    } else {
      XCTFail("level object did not evaluate")
    }
  }

  func testSetLevelReturningAValueIsMalformed() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        fanDevice(
          "FAN0",
          fanInformation() + fanPerformanceStates(0, [fanState(control: 0, tripPoint: 0)])
            + wakeMethod("_FSL", argumentCount: 1, body: wakeReturn(wakeInteger(0)))
            + wakeMethod0(
              "_FST", returning: wakePackage([wakeInteger(0), wakeInteger(0), wakeInteger(0)])))))
    // The argument shape is correct, so the scan accepts the device; the
    // return value is malformed only when the method is invoked.
    XCTAssertNil(decodeFans(&acpi).failure)
    let node = try lookup(&acpi, "\\_SB.FAN0")
    XCTAssertEqual(
      acpiInvokeFanSetLevel(&acpi, fan: node, level: 0).failure, .malformedFan)
  }

  func testNotifyArithmeticIsExact() {
    XCTAssertEqual(acpiFanNotify(value: 0x80), .speedStatus)
    XCTAssertEqual(acpiFanNotify(value: 0x81), .unsupported(0x81))
    XCTAssertEqual(acpiFanNotify(value: 0), .unsupported(0))
  }
}
