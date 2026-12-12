import TarwinDevice
import XCTest

/// A register-level VF BAR model. Low memory BAR bits are hardwired shape,
/// address bits above the measured size are writable, and an all-ones write
/// exposes the sizing mask exactly as a PCI base register does.
final class SriovBarConfigMachine {
  struct BarModel {
    var hardwired: UInt32
    var writable: UInt32
  }

  var words: [UInt32]
  var barModels: [UInt32: BarModel] = [:]
  var writes: [(offset: UInt32, width: UInt8, value: UInt32)] = []
  var refuseWrites = false
  var dropReads = false

  init(control: UInt16 = 0x10) {
    words = [UInt32](repeating: 0, count: 1_024)
    setControl(control)

    // BAR 0: prefetchable 32-bit, 64 KiB. BAR 1/2: non-prefetchable
    // 64-bit, 1 MiB. BAR 3 and above are unimplemented zero registers.
    barModels[0x124] = BarModel(hardwired: 8, writable: 0xffff_0000)
    barModels[0x128] = BarModel(hardwired: 4, writable: 0xfff0_0000)
    barModels[0x12c] = BarModel(hardwired: 0, writable: 0)
    barModels[0x130] = BarModel(hardwired: 0, writable: 0)
    barModels[0x134] = BarModel(hardwired: 0, writable: 0)
    barModels[0x138] = BarModel(hardwired: 0, writable: 0)
    words[0x124 / 4] = 0x1234_0008
    words[0x128 / 4] = 0x0000_0004
    words[0x12c / 4] = 0
  }

  func setControl(_ value: UInt16) {
    let status = words[0x108 / 4] & 0xffff_0000
    words[0x108 / 4] = status | UInt32(value)
  }

  func read16(_ offset: UInt32) -> UInt16? {
    guard !dropReads else { return nil }
    let word = words[Int(offset / 4)]
    return offset & 2 == 0
      ? UInt16(truncatingIfNeeded: word)
      : UInt16(truncatingIfNeeded: word >> 16)
  }

  func read32(_ offset: UInt32) -> UInt32? {
    guard !dropReads else { return nil }
    return words[Int(offset / 4)]
  }

  func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((offset, 2, UInt32(value)))
    let index = Int(offset / 4)
    if offset & 2 == 0 {
      words[index] = (words[index] & 0xffff_0000) | UInt32(value)
    } else {
      words[index] = (words[index] & 0xffff) | UInt32(value) << 16
    }
    return true
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard !refuseWrites else { return false }
    writes.append((offset, 4, value))
    if let model = barModels[offset] {
      words[Int(offset / 4)] =
        value == 0xffff_ffff
        ? model.writable | model.hardwired
        : (value & model.writable) | model.hardwired
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }
}

struct SriovBarAccess: PciSriovConfigAccess {
  let machine: SriovBarConfigMachine
  func now() -> UInt64 { 0 }
  mutating func read16(_ offset: UInt32) -> UInt16? { machine.read16(offset) }
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    machine.write16(offset, value)
  }
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func sriovBarFacts(control: UInt16 = 0x10) -> PciSriovConfigurationFacts {
  var dwords = InlineArray<16, UInt32>(repeating: 0)
  dwords[0] = 0x0001_0010
  dwords[1] = 2  // ARI Capable Hierarchy Preserved, no migration.
  dwords[2] = UInt32(control)
  dwords[3] = 4 | 4 << 16
  dwords[4] = 0
  dwords[5] = 0x10 | 2 << 16
  dwords[6] = 0x1042 << 16
  dwords[7] = 0x11
  dwords[8] = 0
  dwords[9] = 8  // BAR0: prefetchable 32-bit memory shape.
  dwords[10] = 4  // BAR1: non-prefetchable 64-bit memory shape.
  dwords[11] = 0  // BAR1 upper dword.
  return PciSriovConfigurationFacts(
    capability: PciSriovCapabilityFacts(offset: 0x100, dwords: dwords)!)
}

private func makeResources(
  _ machine: SriovBarConfigMachine,
  facts: PciSriovConfigurationFacts = sriovBarFacts()
) -> PciSriovBarResources {
  _ = machine
  return PciSriovBarResources(facts: facts)!
}

private func sizeResources(
  _ resources: inout PciSriovBarResources, machine: SriovBarConfigMachine
) -> Result<PciSriovSizedBarSet, PciSriovBarResourceRejection> {
  var access = SriovBarAccess(machine: machine)
  return resources.size(access: &access)
}

private func assignResources(
  _ resources: inout PciSriovBarResources, machine: SriovBarConfigMachine,
  _ apertures: PciSriovBarApertureSet, vfCount: UInt16, systemPageBytes: UInt64
) -> Result<Void, PciSriovBarResourceRejection> {
  var access = SriovBarAccess(machine: machine)
  return resources.assign(
    access: &access, apertures, vfCount: vfCount, systemPageBytes: systemPageBytes)
}

private func measuredBars(
  _ resources: inout PciSriovBarResources, machine: SriovBarConfigMachine
) -> PciSriovSizedBarSet {
  switch sizeResources(&resources, machine: machine) {
  case .success(let bars): return bars
  case .failure(let rejection):
    fatalError("unexpected sizing rejection: \(rejection)")
  }
}

final class PciSriovBarResourceTests: XCTestCase {
  func testSizingMeasures32And64BitBarsAndRestoresEveryOriginalDword() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)

    let bars = measuredBars(&resources, machine: machine)
    XCTAssertEqual(bars.count, 2)
    XCTAssertEqual(bars.bar(for: 0)?.bytes, 65_536)
    XCTAssertEqual(bars.bar(for: 0)?.wide, false)
    XCTAssertEqual(bars.bar(for: 0)?.prefetchable, true)
    XCTAssertEqual(bars.bar(for: 1)?.bytes, 1_048_576)
    XCTAssertEqual(bars.bar(for: 1)?.wide, true)
    XCTAssertEqual(bars.bar(for: 1)?.prefetchable, false)

    XCTAssertEqual(machine.read32(0x124), 0x1234_0008)
    XCTAssertEqual(machine.read32(0x128), 0x0000_0004)
    XCTAssertEqual(machine.read32(0x12c), 0)
    XCTAssertEqual(
      machine.writes.map { $0.offset },
      [0x124, 0x124, 0x128, 0x128, 0x12c, 0x12c, 0x130, 0x130, 0x134, 0x134, 0x138, 0x138])
    XCTAssertEqual(
      machine.writes.map { $0.value },
      [
        0xffff_ffff, 0x1234_0008, 0xffff_ffff, 0x0000_0004, 0xffff_ffff, 0,
        0xffff_ffff, 0, 0xffff_ffff, 0, 0xffff_ffff, 0,
      ])
  }

  func testEnabledVfDecodeRefusesSizingBeforeAnyBarWrite() {
    let machine = SriovBarConfigMachine(control: 0x19)
    var resources = makeResources(machine, facts: sriovBarFacts(control: 0x19))

    switch sizeResources(&resources, machine: machine) {
    case .failure(.vfDecodeEnabled): break
    default: XCTFail("enabled VF decode was not exact sequencing evidence")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testContradictoryHardwiredShapeAndTransactionFailureFailClosed() {
    let malformed = SriovBarConfigMachine()
    malformed.barModels[0x124]?.hardwired = 0
    var malformedResources = makeResources(malformed)
    switch sizeResources(&malformedResources, machine: malformed) {
    case .failure(.malformedBar): break
    default: XCTFail("a changing hardwired BAR shape was accepted")
    }
    XCTAssertTrue(malformed.writes.isEmpty)

    let refusing = SriovBarConfigMachine()
    refusing.refuseWrites = true
    var failedResources = makeResources(refusing)
    switch sizeResources(&failedResources, machine: refusing) {
    case .failure(.transactionFault): break
    default: XCTFail("a failed sizing transaction was accepted")
    }

    let unreadable = SriovBarConfigMachine()
    unreadable.dropReads = true
    var unreadableResources = makeResources(unreadable)
    switch sizeResources(&unreadableResources, machine: unreadable) {
    case .failure(.transactionFault), .failure(.malformedControl): break
    default: XCTFail("a dropped configuration read was accepted")
    }
  }

  func testAssignmentProgramsEveryImplementedBarInCanonicalBarOrder() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    _ = measuredBars(&resources, machine: machine)
    machine.writes.removeAll()

    var apertures = PciSriovBarApertureSet()
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))

    switch assignResources(&resources, machine: machine, apertures, vfCount: 2, systemPageBytes: 4_096) {
    case .success: break
    case .failure(let rejection): XCTFail("assignment rejected valid apertures: \(rejection)")
    }

    // The input order is not hardware order: BAR0 first, then the high
    // dword of 64-bit BAR1 before its low dword so no wide BAR transiently
    // combines a new low base with a stale high base.
    XCTAssertEqual(
      machine.writes.map { $0.offset }, [0x124, 0x12c, 0x128])
    XCTAssertEqual(
      machine.writes.map { $0.value }, [0x8000_0008, 1, 4])
    XCTAssertEqual(machine.read32(0x124), 0x8000_0008)
    XCTAssertEqual(machine.read32(0x128), 4)
    XCTAssertEqual(machine.read32(0x12c), 1)
  }

  func testAssignmentRejectsIncompleteOverlappingOrMisalignedEvidenceWithoutWrites() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    _ = measuredBars(&resources, machine: machine)
    machine.writes.removeAll()

    var missing = PciSriovBarApertureSet()
    XCTAssertTrue(
      missing.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))
    switch assignResources(&resources, machine: machine, missing, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("incomplete implemented-BAR coverage was accepted")
    }

    var misaligned = missing
    XCTAssertTrue(
      misaligned.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_1000, length: 2 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, misaligned, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("a base below the VF BAR's natural alignment was accepted")
    }

    var overlapping = PciSriovBarApertureSet()
    XCTAssertTrue(
      overlapping.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))
    XCTAssertTrue(
      overlapping.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x8001_0000, length: 2 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, overlapping, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("overlapping VF BAR apertures were accepted")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testAssignmentRejectsPerVfEvidenceOutsideTheSelectedSystemPageGranularity() {
    let machine = SriovBarConfigMachine()
    machine.barModels[0x124]?.writable = 0xffff_f000  // BAR0 measures 4 KiB.
    var resources = makeResources(machine)
    let bars = measuredBars(&resources, machine: machine)
    XCTAssertEqual(bars.bar(for: 0)?.bytes, 4_096)
    machine.writes.removeAll()

    var apertures = PciSriovBarApertureSet()
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 4 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, apertures, vfCount: 2, systemPageBytes: 65_536) {
    case .failure(.invalidAperture): break
    default: XCTFail("a VF BAR smaller than the selected system page was accepted")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testAssignmentBeforeThisMachineSizingHasNoResourceAuthority() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    var apertures = PciSriovBarApertureSet()
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))

    switch assignResources(&resources, machine: machine, apertures, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.unmeasured): break
    default: XCTFail("caller-restated BAR evidence reached assignment")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testFailedRemeasurementRetiresTheEarlierSizingAuthority() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    _ = measuredBars(&resources, machine: machine)
    machine.dropReads = true
    switch sizeResources(&resources, machine: machine) {
    case .failure(.malformedControl): break
    default: XCTFail("a dropped control read was not exact sizing failure evidence")
    }
    machine.dropReads = false

    var apertures = PciSriovBarApertureSet()
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 2 * 65_536))!))
    XCTAssertTrue(
      apertures.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    machine.writes.removeAll()
    switch assignResources(&resources, machine: machine, apertures, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.unmeasured): break
    default: XCTFail("evidence from before a failed remeasurement reached assignment")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testAssignmentRejectsUnsupportedSystemPagesAndShortAggregateCapacity() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    _ = measuredBars(&resources, machine: machine)
    machine.writes.removeAll()

    var full = PciSriovBarApertureSet()
    XCTAssertTrue(
      full.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 4 * 65_536))!))
    XCTAssertTrue(
      full.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, full, vfCount: 2, systemPageBytes: 8_192) {
    case .failure(.invalidAperture): break
    default: XCTFail("an unsupported system page size was accepted")
    }

    var short = PciSriovBarApertureSet()
    XCTAssertTrue(
      short.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0x8000_0000, length: 2 * 65_536))!))
    XCTAssertTrue(
      short.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 1_048_576))!))
    switch assignResources(&resources, machine: machine, short, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("an aperture shorter than the enabled VF count was accepted")
    }
    XCTAssertTrue(machine.writes.isEmpty)
  }

  func testAssignmentRejectsA32BitWindowCrossing4GiBAndEnabledDecode() {
    let machine = SriovBarConfigMachine()
    var resources = makeResources(machine)
    _ = measuredBars(&resources, machine: machine)
    machine.writes.removeAll()

    var exactEnd = PciSriovBarApertureSet()
    let narrowBytes = UInt64(4 * 65_536)
    XCTAssertTrue(
      exactEnd.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: (UInt64(1) << 32) - narrowBytes, length: narrowBytes))!))
    XCTAssertTrue(
      exactEnd.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, exactEnd, vfCount: 2, systemPageBytes: 4_096) {
    case .success: break
    case .failure(let rejection): XCTFail("a 32-bit VF BAR ending exactly at 4 GiB was rejected: \(rejection)")
    }

    var highResources = makeResources(machine)
    _ = measuredBars(&highResources, machine: machine)
    var high = PciSriovBarApertureSet()
    XCTAssertTrue(
      high.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0xffff_ffff_ffff_0000, length: 0x1_0000))!))
    XCTAssertTrue(
      high.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    machine.writes.removeAll()
    switch assignResources(&highResources, machine: machine, high, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("a high 32-bit VF BAR aperture overflowed validation instead of rejecting")
    }
    XCTAssertTrue(machine.writes.isEmpty)

    var crossing = PciSriovBarApertureSet()
    XCTAssertTrue(
      crossing.insert(
        PciSriovBarAperture(
          barIndex: 0,
          range: DeviceRange(base: 0xffff_0000, length: 4 * 65_536))!))
    XCTAssertTrue(
      crossing.insert(
        PciSriovBarAperture(
          barIndex: 1,
          range: DeviceRange(base: 0x1_0000_0000, length: 2 * 1_048_576))!))
    switch assignResources(&resources, machine: machine, crossing, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.invalidAperture): break
    default: XCTFail("a 32-bit VF BAR crossing 4 GiB was accepted")
    }
    XCTAssertTrue(machine.writes.isEmpty)

    let enabledMachine = SriovBarConfigMachine(control: 0x19)
    var enabledResources = makeResources(
      enabledMachine, facts: sriovBarFacts(control: 0x19))
    switch assignResources(&enabledResources, machine: enabledMachine, crossing, vfCount: 2, systemPageBytes: 4_096) {
    case .failure(.vfDecodeEnabled): break
    default: XCTFail("assignment ran while VF decode was enabled")
    }
    XCTAssertTrue(enabledMachine.writes.isEmpty)
  }
}
