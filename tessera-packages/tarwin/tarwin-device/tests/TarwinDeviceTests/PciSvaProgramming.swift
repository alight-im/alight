import TarwinDevice
import XCTest

/// A register-level PCIe function with ATS, PRI and PASID extended
/// capabilities. Configuration writes complete synchronously except for the
/// test-controlled PRI stop evidence; PRI status bits one and two are RW1C.
private final class SvaConfigMachine {
  var bytes: [UInt8]
  var writes: [(offset: UInt32, width: UInt8, value: UInt32)] = []
  var refuseWrites = false
  var dropReads = false
  var priStopsAfterReset = false

  init() {
    bytes = [UInt8](repeating: 0, count: 4_096)
    set16(0x106, 0)
    set16(0x124, 0)
    set16(0x126, 0x0100)
    set32(0x12c, 0)
    set16(0x146, 0)
  }

  func read8(_ offset: UInt32) -> UInt8 { bytes[Int(offset)] }

  func set16(_ offset: UInt32, _ value: UInt16) {
    bytes[Int(offset)] = UInt8(truncatingIfNeeded: value)
    bytes[Int(offset) + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }

  func set32(_ offset: UInt32, _ value: UInt32) {
    for index in 0..<4 { bytes[Int(offset) + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  func read16(_ offset: UInt32) -> UInt16? {
    guard !dropReads else { return nil }
    return UInt16(read8(offset)) | UInt16(read8(offset + 1)) << 8
  }

  func read32(_ offset: UInt32) -> UInt32? {
    guard !dropReads else { return nil }
    var value: UInt32 = 0
    for index in 0..<4 { value |= UInt32(read8(offset + UInt32(index))) << (index * 8) }
    return value
  }

  func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((offset, 2, UInt32(value)))
    if offset == 0x126 {
      // RW1C status events. Status evidence bits outside 0x3 are not changed
      // by the write.
      let current = self.read16(0x126) ?? 0
      set16(0x126, current & ~(value & 0x0003))
      return true
    }
    set16(offset, value)
    if offset == 0x124, value & 0x0002 != 0, priStopsAfterReset {
      set16(0x126, (self.read16(0x126) ?? 0) | 0x0100)
      set16(0x124, value & ~0x0002)
    }
    return true
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((offset, 4, value))
    set32(offset, value)
    return true
  }

  func stopPri() {
    set16(0x126, (read16(0x126) ?? 0) | 0x0100)
    // Reset completion is hardware-owned: the control bit clears when the
    // stopped evidence appears.
    set16(0x124, (read16(0x124) ?? 0) & ~0x0002)
  }
}

private struct SvaAccess: PciSvaConfigAccess {
  let machine: SvaConfigMachine
  mutating func read16(_ offset: UInt32) -> UInt16? { machine.read16(offset) }
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    machine.write16(offset, value)
  }
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func svaFacts(
  atsEnabled: Bool = false, priEnabled: Bool = false, priStopped: Bool = true,
  priEvents: UInt16 = 0, pasidEnabled: Bool = false
) -> PciSvaConfigurationFacts {
  let atsControl: UInt32 = (atsEnabled ? 0x8000 : 0)
  let atsBody = UInt32(0x21) | atsControl << 16
  let priControl = UInt32(priEnabled ? 1 : 0)
  let priStatus = UInt32((priStopped ? 0x0100 : 0) | priEvents | 0x8000)
  let priControlStatus = priControl | priStatus << 16
  let pasidControl = UInt32(pasidEnabled ? 1 : 0)
  let pasidBody = UInt32(0x1406) | pasidControl << 16
  return PciSvaConfigurationFacts(
    ats: PciAtsCapabilityFacts(offset: 0x100, capabilityControl: atsBody),
    pri: PciPriCapabilityFacts(
      offset: 0x120, controlStatus: priControlStatus,
      maximumOutstanding: 64, allocatedOutstanding: 0),
    pasid: PciPasidCapabilityFacts(offset: 0x140, capabilityControl: pasidBody))
}

private func svaParameters(
  execute: Bool = true, privileged: Bool = true
) -> PciSvaProgrammingParameters {
  PciSvaProgrammingParameters(
    translationUnitShift: 13, pasidWidthBits: 20,
    outstandingPageRequests: 32, executePermission: execute,
    privilegedMode: privileged)!
}

private func makeProgrammer(
  _ machine: SvaConfigMachine, facts: PciSvaConfigurationFacts = svaFacts()
) -> PciSvaFeatureProgrammer<SvaAccess> {
  PciSvaFeatureProgrammer(
    access: SvaAccess(machine: machine), facts: facts, parameters: svaParameters())!
}

private func programmerRejects(
  _ machine: SvaConfigMachine, facts: PciSvaConfigurationFacts,
  parameters: PciSvaProgrammingParameters
) -> Bool {
  let programmer = PciSvaFeatureProgrammer(
    access: SvaAccess(machine: machine), facts: facts, parameters: parameters)
  switch programmer {
  case .none: return true
  case .some: return false
  }
}

final class PciSvaProgrammingTests: XCTestCase {
  func testQuiescentEnableProgramsInPasidPriThenAtsOrder() {
    let machine = SvaConfigMachine()
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable(), .complete)
    XCTAssertEqual(
      machine.writes.map { $0.offset },
      [0x106, 0x146, 0x12c, 0x124, 0x106])
    XCTAssertEqual(machine.writes[0].value, 1)  // STU 13 encodes shift minus 12.
    XCTAssertEqual(machine.writes[1].value, 7)  // PASID, execute and privileged enables.
    XCTAssertEqual(machine.writes[2].value, 32)
    XCTAssertEqual(machine.writes[3].value, 1)
    XCTAssertEqual(machine.writes[4].value, 0x8001)
    XCTAssertEqual(machine.read16(0x106), 0x8001)
    XCTAssertEqual(machine.read16(0x146), 7)
    XCTAssertEqual(machine.read32(0x12c), 32)
    XCTAssertEqual(machine.read16(0x124), 1)
  }

  func testFirmwareEnabledStateIsFencedAndPriResetBeforeProgramming() {
    let machine = SvaConfigMachine()
    machine.set16(0x106, 0x8004)
    machine.set16(0x124, 1)
    machine.set16(0x126, 0x8003)
    machine.set16(0x146, 7)
    var programmer = makeProgrammer(
      machine,
      facts: svaFacts(atsEnabled: true, priEnabled: true, priStopped: false, priEvents: 3, pasidEnabled: true))

    XCTAssertEqual(programmer.enable(), .uncertain)
    XCTAssertTrue(programmer.inProgress)
    XCTAssertEqual(programmer.disable(), .busy)
    XCTAssertEqual(Array(machine.writes.prefix(3).map { $0.offset }), [0x106, 0x124, 0x124])
    XCTAssertEqual(machine.writes[0].value, 0x0004)
    XCTAssertEqual(machine.writes[1].value, 0)
    XCTAssertEqual(machine.writes[2].value, 2)
    XCTAssertFalse(machine.writes.contains { $0.value & 0x8000 != 0 && $0.offset == 0x106 })

    machine.stopPri()
    XCTAssertEqual(programmer.enable(), .complete)
    let offsets = machine.writes.map { $0.offset }
    XCTAssertLessThan(offsets.firstIndex(of: 0x126)!, offsets.lastIndex(of: 0x106)!)
    XCTAssertEqual(machine.read16(0x126)! & 3, 0)
    XCTAssertEqual(machine.read16(0x106), 0x8001)
    XCTAssertEqual(machine.read16(0x146), 7)
    XCTAssertEqual(machine.read16(0x124), 1)
  }

  func testPriResetAlreadyInFlightIsNotStrobedAgain() {
    let machine = SvaConfigMachine()
    machine.set16(0x124, 3)
    machine.set16(0x126, 0x8000)
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable(), .uncertain)
    XCTAssertEqual(machine.writes.map { $0.offset }, [0x124])
    XCTAssertEqual(machine.writes[0].value, 2)  // PRI off while preserving the active reset.

    machine.stopPri()
    XCTAssertEqual(programmer.enable(), .complete)
    XCTAssertEqual(machine.writes.filter { $0.offset == 0x124 && $0.value == 2 }.count, 1)
  }

  func testTeardownDisablesAtsFirstAndReleasesPriBeforePasid() {
    let machine = SvaConfigMachine()
    var programmer = makeProgrammer(machine)
    XCTAssertEqual(programmer.enable(), .complete)
    machine.writes.removeAll()
    machine.set16(0x126, 0x8000)  // Enabling PRI consumed the stopped evidence.

    XCTAssertEqual(programmer.disable(), .uncertain)
    XCTAssertEqual(Array(machine.writes.prefix(3).map { $0.offset }), [0x106, 0x124, 0x124])
    XCTAssertEqual(machine.writes[0].value, 1)  // ATS off, STU preserved.
    XCTAssertEqual(machine.writes[1].value, 0)  // PRI off.
    XCTAssertEqual(machine.writes[2].value, 2)  // PRI reset.
    XCTAssertEqual(programmer.enable(), .busy)

    machine.stopPri()
    XCTAssertEqual(programmer.disable(), .complete)
    let offsets = machine.writes.map { $0.offset }
    XCTAssertLessThan(offsets.firstIndex(of: 0x106)!, offsets.firstIndex(of: 0x124)!)
    XCTAssertLessThan(offsets.firstIndex(of: 0x12c)!, offsets.lastIndex(of: 0x146)!)
    XCTAssertEqual(machine.read32(0x12c), 0)
    XCTAssertEqual(machine.read16(0x146), 0)
    XCTAssertEqual(machine.read16(0x106), 1)
    XCTAssertFalse(programmer.inProgress)
  }

  func testMalformedLiveControlAndFailedTransactionsAreExactFaults() {
    let malformed = SvaConfigMachine()
    malformed.set16(0x106, 0x4000)
    var bad = makeProgrammer(malformed)
    XCTAssertEqual(bad.enable(), .fault)
    XCTAssertEqual(malformed.writes.count, 0)

    let refusing = SvaConfigMachine()
    refusing.refuseWrites = true
    var failed = makeProgrammer(refusing)
    XCTAssertEqual(failed.enable(), .fault)
    // The first write is ATS translation-unit programming only after the
    // already-quiescent fence phases; nothing is treated as enabled.
    XCTAssertEqual(refusing.read16(0x106), 0)
    XCTAssertEqual(refusing.read16(0x146), 0)
  }

  func testUnsupportedPermissionsOrGeometryDoNotConstructAProgrammer() {
    let machine = SvaConfigMachine()
    let noPermissionBits = PciSvaConfigurationFacts(
      ats: svaFacts().ats, pri: svaFacts().pri,
      pasid: PciPasidCapabilityFacts(offset: 0x140, capabilityControl: 0x1400))
    XCTAssertTrue(
      programmerRejects(
        machine, facts: noPermissionBits,
        parameters: svaParameters(execute: true, privileged: true)))

    let narrowPasid = PciSvaConfigurationFacts(
      ats: svaFacts().ats, pri: svaFacts().pri,
      pasid: PciPasidCapabilityFacts(offset: 0x140, capabilityControl: 0x1006))
    XCTAssertTrue(
      programmerRejects(
        machine, facts: narrowPasid,
        parameters: svaParameters(execute: false, privileged: false)))

    XCTAssertNil(
      PciSvaProgrammingParameters(
        translationUnitShift: 11, pasidWidthBits: 20,
        outstandingPageRequests: 32, executePermission: false,
        privilegedMode: false))
    XCTAssertNil(
      PciSvaProgrammingParameters(
        translationUnitShift: 13, pasidWidthBits: 20,
        outstandingPageRequests: 0, executePermission: false,
        privilegedMode: false))
  }
}
