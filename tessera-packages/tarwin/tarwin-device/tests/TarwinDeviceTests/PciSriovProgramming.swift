import TarwinDevice
import XCTest

/// A register-level SR-IOV physical function. Configuration transactions
/// complete synchronously unless the test refuses them; First VF Offset and
/// VF Stride deliberately change when NumVFs is written because PCIe permits
/// that NumVFs-dependent geometry.
final class SriovConfigMachine {
  var bytes: [UInt8]
  var writes: [(offset: UInt32, width: UInt8, value: UInt32)] = []
  var now: UInt64 = 0
  var refuseWrites = false
  var dropReads = false
  var geometryWithVfs: UInt32 = 0x18 | 3 << 16

  init(control: UInt16 = 0x10, status: UInt16 = 0, numVFs: UInt16 = 0) {
    bytes = [UInt8](repeating: 0, count: 4_096)
    set16(0x108, control)
    set16(0x10a, status)
    set16(0x110, numVFs)
    set32(0x114, 0)  // The enumeration-time geometry sample may be unusable.
    set32(0x120, 0)
  }

  private func read8(_ offset: UInt32) -> UInt8 { bytes[Int(offset)] }

  func set16(_ offset: UInt32, _ value: UInt16) {
    bytes[Int(offset)] = UInt8(truncatingIfNeeded: value)
    bytes[Int(offset) + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }

  func set32(_ offset: UInt32, _ value: UInt32) {
    for index in 0..<4 {
      bytes[Int(offset) + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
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
    set16(offset, value)
    if offset == 0x110 {
      set32(0x114, value == 0 ? 0 : geometryWithVfs)
    }
    return true
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((offset, 4, value))
    set32(offset, value)
    return true
  }
}

struct SriovAccess: PciSriovConfigAccess {
  let machine: SriovConfigMachine
  func now() -> UInt64 { machine.now }
  mutating func read16(_ offset: UInt32) -> UInt16? { machine.read16(offset) }
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    machine.write16(offset, value)
  }
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

func sriovFacts(
  control: UInt16 = 0x10, status: UInt16 = 0, numVFs: UInt16 = 0,
  migrationCapable: Bool = false
) -> PciSriovConfigurationFacts {
  var dwords = InlineArray<16, UInt32>(repeating: 0)
  dwords[0] = 0x0001_0010
  dwords[1] = migrationCapable ? 3 : 2
  dwords[2] = UInt32(control) | UInt32(status) << 16
  dwords[3] = 4 | 4 << 16
  dwords[4] = UInt32(numVFs)
  dwords[5] = 0x10 | 2 << 16
  dwords[6] = 0x1042 << 16
  dwords[7] = 0x11
  dwords[8] = 0
  return PciSriovConfigurationFacts(
    capability: PciSriovCapabilityFacts(offset: 0x100, dwords: dwords)!)
}

private func makeProgrammer(
  _ machine: SriovConfigMachine,
  facts: PciSriovConfigurationFacts = sriovFacts(),
  count: UInt16 = 3,
  page: UInt32 = 0x10
) -> PciSriovFeatureProgrammer<SriovAccess> {
  PciSriovFeatureProgrammer(
    access: SriovAccess(machine: machine), facts: facts,
    count: count, systemPageSize: page)!
}

func validGeometry(_ geometry: PciSriovRereadGeometry) -> Bool {
  geometry.firstVFOffset == 0x18 && geometry.vfStride == 3
}

private func programmerConstructs(
  _ machine: SriovConfigMachine,
  facts: PciSriovConfigurationFacts = sriovFacts(),
  count: UInt16,
  page: UInt32
) -> Bool {
  let programmer = PciSriovFeatureProgrammer(
    access: SriovAccess(machine: machine), facts: facts,
    count: count, systemPageSize: page)
  switch programmer {
  case .none: return false
  case .some: return true
  }
}

final class PciSriovProgrammingTests: XCTestCase {
  func testEnableProgramsPageNumvfsGeometryControlAndConsumesThe100msBoundary() {
    let machine = SriovConfigMachine()
    var programmer = makeProgrammer(machine)
    var validated: PciSriovRereadGeometry?

    XCTAssertEqual(
      programmer.enable { geometry in
        validated = geometry
        return validGeometry(geometry)
      }, .uncertain)
    XCTAssertTrue(programmer.inProgress)
    XCTAssertEqual(validated, PciSriovRereadGeometry(firstVFOffset: 0x18, vfStride: 3))
    XCTAssertEqual(programmer.rereadGeometry, validated)
    XCTAssertEqual(
      machine.writes.map { $0.offset }, [0x120, 0x110, 0x108])
    XCTAssertEqual(machine.writes.map { $0.width }, [4, 2, 2])
    XCTAssertEqual(machine.writes[0].value, 0x10)
    XCTAssertEqual(machine.writes[1].value, 3)
    XCTAssertEqual(machine.writes[2].value, 0x19)
    XCTAssertEqual(machine.read16(0x108), 0x19)
    let writeCount = machine.writes.count

    machine.now = PciSriovFeatureProgrammer<SriovAccess>.enableNanoseconds - 1
    XCTAssertEqual(
      programmer.enable(validateGeometry: validGeometry), .uncertain)
    XCTAssertEqual(machine.writes.count, writeCount)

    machine.now = PciSriovFeatureProgrammer<SriovAccess>.enableNanoseconds
    XCTAssertEqual(
      programmer.enable(validateGeometry: validGeometry), .complete)
    XCTAssertFalse(programmer.inProgress)
    XCTAssertEqual(machine.writes.count, writeCount)
  }

  func testGeometryRefusalUnwindsNumvfsBeforeAnyVfBecomesVisible() {
    let machine = SriovConfigMachine()
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable { _ in false }, .unsupported)
    XCTAssertFalse(programmer.inProgress)
    XCTAssertEqual(
      machine.writes.map { $0.offset }, [0x120, 0x110, 0x110])
    XCTAssertEqual(machine.writes.map { $0.value }, [0x10, 3, 0])
    XCTAssertEqual(machine.read16(0x108), 0x10)
    XCTAssertEqual(machine.read16(0x110), 0)
  }

  func testFirmwareEnabledStateIsFencedForOneSecondBeforeProgramming() {
    let machine = SriovConfigMachine(control: 0x19, numVFs: 2)
    var programmer = makeProgrammer(machine)
    machine.now = 50

    XCTAssertEqual(programmer.enable(validateGeometry: validGeometry), .uncertain)
    XCTAssertEqual(machine.writes.map { $0.offset }, [0x108])
    XCTAssertEqual(machine.writes[0].value, 0x10)
    XCTAssertEqual(programmer.disable(), .busy)

    machine.now = 50 + PciSriovFeatureProgrammer<SriovAccess>.disableNanoseconds - 1
    XCTAssertEqual(programmer.enable(validateGeometry: validGeometry), .uncertain)
    XCTAssertEqual(machine.writes.count, 1)

    machine.now += 1
    XCTAssertEqual(programmer.enable(validateGeometry: validGeometry), .uncertain)
    XCTAssertEqual(
      machine.writes.map { $0.offset }, [0x108, 0x120, 0x110, 0x108])
    XCTAssertEqual(machine.writes[3].value, 0x19)

    machine.now += PciSriovFeatureProgrammer<SriovAccess>.enableNanoseconds
    XCTAssertEqual(programmer.enable(validateGeometry: validGeometry), .complete)
    XCTAssertEqual(machine.read16(0x108), 0x19)
    XCTAssertEqual(machine.read16(0x110), 3)
  }

  func testDisableClearsControlWaitsOneSecondThenRestoresNumvfsZero() {
    let machine = SriovConfigMachine(control: 0x19, numVFs: 3)
    var programmer = makeProgrammer(machine)
    machine.now = 1_000

    XCTAssertEqual(programmer.disable(), .uncertain)
    XCTAssertEqual(machine.writes.map { $0.offset }, [0x108])
    XCTAssertEqual(machine.writes[0].value, 0x10)
    XCTAssertEqual(programmer.enable(validateGeometry: validGeometry), .busy)

    machine.now = 1_000 + PciSriovFeatureProgrammer<SriovAccess>.disableNanoseconds - 1
    XCTAssertEqual(programmer.disable(), .uncertain)
    XCTAssertEqual(machine.read16(0x110), 3)

    machine.now += 1
    XCTAssertEqual(programmer.disable(), .complete)
    XCTAssertEqual(machine.writes.map { $0.offset }, [0x108, 0x110])
    XCTAssertEqual(machine.writes[1].value, 0)
    XCTAssertEqual(machine.read16(0x108), 0x10)
    XCTAssertEqual(machine.read16(0x110), 0)

    machine.writes.removeAll()
    XCTAssertEqual(programmer.disable(), .complete)
    XCTAssertEqual(machine.writes.count, 0)
  }

  func testMalformedLiveControlAndFailedTransactionsAreFaultsWithoutEnablement() {
    let malformed = SriovConfigMachine(control: 0x30)
    var bad = makeProgrammer(malformed)
    XCTAssertEqual(bad.enable(validateGeometry: validGeometry), .fault)
    XCTAssertEqual(malformed.writes.count, 0)

    let refusing = SriovConfigMachine()
    refusing.refuseWrites = true
    var failed = makeProgrammer(refusing)
    XCTAssertEqual(failed.enable(validateGeometry: validGeometry), .fault)
    XCTAssertEqual(refusing.read16(0x108), 0x10)
    XCTAssertEqual(refusing.read16(0x110), 0)
    XCTAssertEqual(refusing.read32(0x120), 0)

    let dropped = SriovConfigMachine()
    dropped.dropReads = true
    var unreadable = makeProgrammer(dropped)
    XCTAssertEqual(unreadable.disable(), .fault)
    XCTAssertEqual(dropped.writes.count, 0)
  }

  func testConstructorRejectsGeometryOrPageOutsideTrustedCapability() {
    let machine = SriovConfigMachine()
    XCTAssertFalse(programmerConstructs(machine, count: 5, page: 0x10))
    XCTAssertFalse(programmerConstructs(machine, count: 1, page: 0x12))
    XCTAssertFalse(programmerConstructs(machine, count: 0, page: 0x10))
    XCTAssertTrue(programmerConstructs(machine, count: 4, page: 0x1))
  }
}
