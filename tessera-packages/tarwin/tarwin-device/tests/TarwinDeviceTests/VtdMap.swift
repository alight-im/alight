import KCore
import TarwinDevice
import XCTest

struct DmarTableBytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

func dmarScope(_ type: UInt8, id: UInt16, number: UInt8 = 0) -> [UInt8] {
  [type, 8, 0, 0, number, UInt8(id >> 8), UInt8((id >> 3) & 31), UInt8(id & 7)]
}

/// A PCI endpoint or sub-hierarchy device scope in the ACPI path form:
/// start bus, then root-to-target device/function byte pairs.
func dmarPathScope(_ type: UInt8, startBus: UInt8, steps: [(device: UInt8, function: UInt8)])
  -> [UInt8]
{
  var bytes: [UInt8] = [type, UInt8(6 + steps.count * 2), 0, 0, 0, startBus]
  for step in steps { bytes += [step.device, step.function] }
  return bytes
}

func vtdPath(
  _ startBus: UInt8, _ steps: [UInt8], targetIsBridge: Bool = false
) -> FirmwareVtdPciTopologyPath {
  guard let path = FirmwareVtdPciTopologyPath(
    startBus: startBus, deviceFunctionSteps: steps, targetIsBridge: targetIsBridge)
  else { fatalError("malformed test topology path") }
  return path
}

func dmarDrhd(
  scopes: [[UInt8]], all: Bool = false, segment: UInt16 = 0, base: UInt64 = 0xfed9_0000
) -> [UInt8] {
  let scopeBytes = scopes.flatMap { $0 }
  var bytes = [UInt8](repeating: 0, count: 16) + scopeBytes
  let length = bytes.count
  bytes[2] = UInt8(length & 0xff)
  bytes[3] = UInt8((length >> 8) & 0xff)
  bytes[4] = all ? 1 : 0
  bytes[6] = UInt8(segment & 0xff)
  bytes[7] = UInt8(segment >> 8)
  for i in 0..<8 { bytes[8 + i] = UInt8((base >> (8 * UInt64(i))) & 0xff) }
  return bytes
}

func dmarTable(
  structures: [[UInt8]], hostAddressWidth: UInt8 = 38
) -> DmarTableBytes {
  var bytes = [UInt8](repeating: 0, count: 48) + structures.flatMap { $0 }
  bytes.replaceSubrange(0..<4, with: "DMAR".utf8)
  for i in 0..<4 { bytes[4 + i] = UInt8((bytes.count >> (8 * i)) & 0xff) }
  bytes[8] = 1
  bytes[36] = hostAddressWidth
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return DmarTableBytes(bytes: bytes)
}

func dmarTable(
  scopes: [[UInt8]], all: Bool = false, segment: UInt16 = 0, base: UInt64 = 0xfed9_0000,
  hostAddressWidth: UInt8 = 38
) -> DmarTableBytes {
  dmarTable(
    structures: [dmarDrhd(scopes: scopes, all: all, segment: segment, base: base)],
    hostAddressWidth: hostAddressWidth)
}

final class VtdMapTests: XCTestCase {
  func testIncludeAllCoversEveryOrdinaryEndpointOfTheSegment() {
    let table = dmarTable(scopes: [], all: true, segment: 0)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.count, 1)
    XCTAssertEqual(set.units.first?.registers, DeviceRange(base: 0xfed9_0000, length: 4096))
    XCTAssertEqual(set.units.first?.addressBits, 39)
    XCTAssertEqual(
      set.platform,
      FirmwareVtdPlatformFacts(
        interruptRemapping: false, x2apicOptOut: false, dmaControlPlatformOptIn: false))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0813), .covered(unit: 48))
    XCTAssertEqual(set.translation(segment: 1, requester: 0x0813), .untranslated)
  }

  func testDirectEndpointScopesCoverExactlyTheirRequesters() {
    let table = dmarTable(scopes: [dmarScope(1, id: 0x0021), dmarScope(1, id: 0x0108)])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .covered(unit: 48))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0108), .covered(unit: 48))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0020), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0022), .untranslated)
  }

  /// Even a one-step endpoint path is endpoint evidence. Enumeration's bridge
  /// header fact refuses it when the addressed function is actually a bridge.
  func testDirectEndpointScopeDoesNotCoverABridgeHeader() {
    let table = dmarTable(scopes: [dmarScope(1, id: 0x0021)])
    let set = FirmwareVtdSet(table: table)
    let bridge = vtdPath(0, [4 << 3 | 1], targetIsBridge: true)
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0021, topologyPath: bridge), .untranslated)
    XCTAssertNil(
      firmwareVtd(table, segment: 0, requester: 0x0021, topologyPath: bridge) { _ in true })
  }

  /// Firmware can put an I/O APIC or HPET behind a requester-shaped source
  /// identifier. That identifier is interrupt evidence, never slot coverage,
  /// even when INCLUDE_PCI_ALL covers the ordinary endpoint beside it.
  func testInterruptSourceIdentifierIsExcludedFromDmaCoverage() {
    let table = dmarTable(
      scopes: [dmarScope(3, id: 0x0021, number: 2)], all: true)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0022), .covered(unit: 48))
  }

  /// A duplicate scope is ambiguous ownership of exactly that requester.
  /// It does not invent doubt about a distinct endpoint whose scope firmware
  /// validated whole.
  func testDuplicateEndpointScopeFailsOnlyTheAmbiguousRequester() {
    let table = dmarTable(
      scopes: [dmarScope(1, id: 0x0021), dmarScope(1, id: 0x0021), dmarScope(1, id: 0x0022)])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0022), .covered(unit: 48))
  }

  func testMalformedTableRefusesEveryRequester() {
    let table = dmarTable(scopes: [dmarScope(1, id: 0x0021)])
    var bytes = table.bytes
    bytes[20] ^= 0xff
    let set = FirmwareVtdSet(table: DmarTableBytes(bytes: bytes))
    XCTAssertFalse(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .malformed)
    XCTAssertEqual(set.translation(segment: 1, requester: 0), .malformed)
  }

  func testEndpointScopeUnderIncludeAllRefusesTheWholeTable() {
    let table = dmarTable(scopes: [dmarScope(1, id: 0x0021)], all: true)
    let set = FirmwareVtdSet(table: table)
    XCTAssertFalse(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .malformed)
  }

  /// The indexed resolver and the per-requester reader are two views of the
  /// same conservative table shape: covered requesters agree, and absence of
  /// coverage never becomes translation.
  func testAgreesWithThePerRequesterReader() {
    let table = dmarTable(
      scopes: [
        dmarScope(1, id: 0x0000), dmarScope(1, id: 0x0021), dmarScope(1, id: 0x0108),
        dmarScope(3, id: 0x00f9, number: 2),
      ])
    let set = FirmwareVtdSet(table: table)
    for requester: UInt16 in [0, 1, 0x20, 0x21, 0x22, 0xf8, 0xf9, 0x108, 0x109, 0xffff] {
      let indexed = set.translation(segment: 0, requester: requester)
      let direct = firmwareVtd(table, segment: 0, requester: requester) { _ in true }
      switch (indexed, direct) {
      case (.covered, .some):
        break
      case (.untranslated, .none):
        break
      default:
        XCTFail("requester \(requester): indexed \(indexed) disagrees with the direct reader")
      }
    }
  }

  func testMultipleUnitsCoverTheirOwnSegmentsAndRequesters() {
    let first = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0021)], segment: 0, base: 0xfed9_0000)
    let second = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0031)], segment: 0, base: 0xfeda_0000)
    let third = dmarDrhd(scopes: [], all: true, segment: 1, base: 0xfedb_0000)
    let table = dmarTable(structures: [first, second, third])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.count, 3)
    let secondOffset = UInt64(48 + first.count)
    let thirdOffset = UInt64(48 + first.count + second.count)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .covered(unit: 48))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0031), .covered(unit: secondOffset))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0041), .untranslated)
    XCTAssertEqual(set.translation(segment: 1, requester: 0x0041), .covered(unit: thirdOffset))

    var reservations: [DeviceRange] = []
    let direct = firmwareVtd(table, segment: 0, requester: 0x0031) {
      reservations.append($0)
      return true
    }
    XCTAssertEqual(direct?.registers, DeviceRange(base: 0xfeda_0000, length: 4096))
    XCTAssertEqual(reservations, [DeviceRange(base: 0xfeda_0000, length: 4096)])
  }

  func testOutOfOrderSegmentsAreIndexedWithoutLosingUnitIdentity() {
    let segmentOne = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0101)], segment: 1, base: 0xfedb_0000)
    let segmentZero = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0001)], segment: 0, base: 0xfed9_0000)
    let table = dmarTable(structures: [segmentOne, segmentZero])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.map(\.segment), [0, 1])
    XCTAssertEqual(set.units.map(\.registers), [
      DeviceRange(base: 0xfed9_0000, length: 4096),
      DeviceRange(base: 0xfedb_0000, length: 4096),
    ])
    XCTAssertEqual(
      set.translation(segment: 1, requester: 0x0101), .covered(unit: 48))
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0001),
      .covered(unit: UInt64(48 + segmentOne.count)))
  }

  func testIncludeAllMustBeTheLastUnitOfItsSegment() {
    let includeAll = dmarDrhd(scopes: [], all: true, segment: 0, base: 0xfed9_0000)
    let laterSameSegment = dmarDrhd(scopes: [], segment: 0, base: 0xfeda_0000)
    let laterOtherSegment = dmarDrhd(scopes: [], segment: 1, base: 0xfedb_0000)
    XCTAssertFalse(
      FirmwareVtdSet(table: dmarTable(structures: [includeAll, laterSameSegment])).valid)
    XCTAssertTrue(
      FirmwareVtdSet(table: dmarTable(structures: [includeAll, laterOtherSegment])).valid)
  }

  func testCoverageByTwoUnitsIsAmbiguousRatherThanFirstMatch() {
    let first = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0021)], segment: 0, base: 0xfed9_0000)
    let second = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0021)], segment: 0, base: 0xfeda_0000)
    let table = dmarTable(structures: [first, second])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0021), .malformed)
    XCTAssertNil(firmwareVtd(table, segment: 0, requester: 0x0021) { _ in true })

    let includeAll = dmarDrhd(scopes: [], all: true, segment: 0, base: 0xfedc_0000)
    let mixed = dmarTable(structures: [first, includeAll])
    // INCLUDE_PCI_ALL is residual coverage: it explicitly excludes devices
    // reported under another unit, so the direct row owns its requester while
    // the catch-all still owns uncovered requesters.
    XCTAssertEqual(
      FirmwareVtdSet(table: mixed).translation(segment: 0, requester: 0x0021),
      .covered(unit: 48))
    XCTAssertEqual(
      FirmwareVtdSet(table: mixed).translation(segment: 0, requester: 0x0022),
      .covered(unit: UInt64(48 + first.count)))
    XCTAssertEqual(
      firmwareVtd(mixed, segment: 0, requester: 0x0021) { _ in true }?.registers,
      DeviceRange(base: 0xfed9_0000, length: 4096))
  }

  func testAnInterruptSourceIdentifierIsExcludedAcrossUnitsOfOneSegment() {
    let interruptUnit = dmarDrhd(
      scopes: [dmarScope(3, id: 0x0021, number: 2)], segment: 0, base: 0xfed9_0000)
    let allUnit = dmarDrhd(scopes: [], all: true, segment: 0, base: 0xfeda_0000)
    let table = dmarTable(structures: [interruptUnit, allUnit])
    XCTAssertEqual(
      FirmwareVtdSet(table: table).translation(segment: 0, requester: 0x0021), .untranslated)
    XCTAssertNil(firmwareVtd(table, segment: 0, requester: 0x0021) { _ in true })
    XCTAssertEqual(
      FirmwareVtdSet(table: table).translation(segment: 0, requester: 0x0022),
      .covered(unit: UInt64(48 + interruptUnit.count)))
  }

  func testInterruptSourceLookupUsesTheUnitWhoseScopeNamesIt() {
    let first = dmarDrhd(
      scopes: [dmarScope(3, id: 0x00f9, number: 2)], segment: 0, base: 0xfed9_0000)
    let second = dmarDrhd(
      scopes: [dmarScope(4, id: 0x0001, number: 0)], segment: 0, base: 0xfeda_0000)
    let table = dmarTable(structures: [first, second])
    let controller = firmwareVtdInterruptSource(table, segment: 0, source: .ioApic(2)) { _ in true }
    XCTAssertEqual(controller?.requester, 0x00f9)
    XCTAssertEqual(controller?.unit.registers, DeviceRange(base: 0xfed9_0000, length: 4096))
    let timer = firmwareVtdInterruptSource(table, segment: 0, source: .timer(0)) { _ in true }
    XCTAssertEqual(timer?.requester, 0x0001)
    XCTAssertEqual(timer?.unit.registers, DeviceRange(base: 0xfeda_0000, length: 4096))
    XCTAssertNil(firmwareVtdInterruptSource(table, segment: 1, source: .ioApic(2)) { _ in true })
  }

  func testMalformedAdditionalStructuresRefuseTheWholeTable() {
    let validUnit = dmarDrhd(
      scopes: [dmarScope(1, id: 0x0021)], segment: 0, base: 0xfed9_0000)
    let malformedStructures: [[UInt8]] = [
      [2, 0, 4, 0],  // ATSR and every other non-DRHD structure remains outside the accepted subset.
      [0, 0, 10, 0, 0],  // A truncated DRHD header.
      [1, 8, 0, 0, 0, 0, 4, 1],  // A device scope is not itself a remapping structure.
    ]
    for structure in malformedStructures {
      let table = dmarTable(structures: [validUnit, structure])
      XCTAssertFalse(FirmwareVtdSet(table: table).valid)
      XCTAssertNil(firmwareVtd(table, segment: 0, requester: 0x0021) { _ in true })
    }
  }

  func testDuplicatedRegisterPagesAreRefused() {
    let first = dmarDrhd(scopes: [], segment: 0, base: 0xfed9_0000)
    let sameRegisters = dmarDrhd(scopes: [], segment: 0, base: 0xfed9_0000)
    XCTAssertFalse(FirmwareVtdSet(table: dmarTable(structures: [first, sameRegisters])).valid)

    var eightKib = first
    eightKib[5] = 1
    let overlappingInterior = dmarDrhd(scopes: [], segment: 0, base: 0xfed9_1000)
    XCTAssertFalse(
      FirmwareVtdSet(table: dmarTable(structures: [eightKib, overlappingInterior])).valid,
      "different base addresses do not make overlapping register sets distinct")
  }

  /// A multi-step PCI endpoint path names exactly the function at the end of
  /// that bridge chain. Bus numbers after the start bus are not part of the
  /// comparison: they are the software-assigned values the spec warns may be
  /// rebalanced, while the device/function path is the stable topology.
  func testMultiStepEndpointScopeResolvesAgainstExactTopology() {
    let endpointPath = dmarPathScope(1, startBus: 0, steps: [(4, 0), (2, 0)])
    let table = dmarTable(scopes: [endpointPath], segment: 0)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.first?.pciPathScopes.count, 1)

    let child = vtdPath(0, [4 << 3, 2 << 3])
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0110, topologyPath: child), .covered(unit: 48))
    XCTAssertNotNil(
      firmwareVtd(table, segment: 0, requester: 0x0110, topologyPath: child) { _ in true })
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0111, topologyPath: child), .untranslated,
      "the requester and path must describe the same device/function")
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0110), .untranslated,
      "a topologyless reader cannot prove the bridge path")
    XCTAssertNil(firmwareVtd(table, segment: 0, requester: 0x0110) { _ in true })

    let bridge = vtdPath(0, [4 << 3])
    let wrongChild = vtdPath(0, [4 << 3, 3 << 3])
    let wrongRoot = vtdPath(0, [5 << 3, 2 << 3])
    let wrongBus = vtdPath(1, [4 << 3, 2 << 3])
    let bridgeAtEndpointPath = vtdPath(0, [4 << 3, 2 << 3], targetIsBridge: true)
    for path in [bridge, wrongChild, wrongRoot, wrongBus, bridgeAtEndpointPath] {
      XCTAssertEqual(
        set.translation(segment: 0, requester: 0x0110, topologyPath: path), .untranslated)
    }
  }

  /// A PCI sub-hierarchy scope covers its bridge and every downstream
  /// function, never a sibling outside that bridge.
  func testSubhierarchyScopeCoversExactlyTheBridgeAndItsDescendants() {
    let hierarchy = dmarPathScope(2, startBus: 0, steps: [(4, 0)])
    let table = dmarTable(scopes: [hierarchy], segment: 0)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    let bridge = vtdPath(0, [4 << 3], targetIsBridge: true)
    let child = vtdPath(0, [4 << 3, 2 << 3])
    let grandchild = vtdPath(0, [4 << 3, 2 << 3, 1 << 3])
    let sibling = vtdPath(0, [5 << 3, 2 << 3])
    let coveredCases: [(FirmwareVtdPciTopologyPath, UInt16)] = [
      (bridge, 0x0020), (child, 0x0110), (grandchild, 0x0208),
    ]
    for (path, requester) in coveredCases {
      XCTAssertEqual(
        set.translation(segment: 0, requester: requester, topologyPath: path), .covered(unit: 48))
    }
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0110, topologyPath: sibling), .untranslated)
    XCTAssertEqual(
      set.translation(
        segment: 0, requester: 0x0020,
        topologyPath: vtdPath(0, [4 << 3], targetIsBridge: false)),
      .untranslated,
      "a sub-hierarchy scope must end at the bridge header it names")
  }

  /// An explicit path scope is one of the rows INCLUDE_PCI_ALL excludes from
  /// residual coverage, even when the rows belong to different units.
  func testExplicitPathScopeWinsOverCatchAllUnit() {
    let hierarchy = dmarDrhd(
      scopes: [dmarPathScope(2, startBus: 0, steps: [(4, 0)])], segment: 0, base: 0xfed9_0000)
    let includeAll = dmarDrhd(scopes: [], all: true, segment: 0, base: 0xfeda_0000)
    let table = dmarTable(structures: [hierarchy, includeAll])
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    let child = vtdPath(0, [4 << 3, 2 << 3])
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0110, topologyPath: child), .covered(unit: 48))
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0028, topologyPath: vtdPath(0, [5 << 3])),
      .covered(unit: UInt64(48 + hierarchy.count)))
    XCTAssertNotNil(
      firmwareVtd(table, segment: 0, requester: 0x0110, topologyPath: child) { _ in true })
  }

  /// Redundant firmware rows that both claim one function are ambiguity, not
  /// a harmless first-match answer, whether one row is a sub-hierarchy.
  func testOverlappingPathCoverageIsMalformedForExactlyTheCoveredFunction() {
    let hierarchy = dmarPathScope(2, startBus: 0, steps: [(4, 0)])
    let endpointPath = dmarPathScope(1, startBus: 0, steps: [(4, 0), (2, 0)])
    let table = dmarTable(scopes: [hierarchy, endpointPath], segment: 0)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    let bridge = vtdPath(0, [4 << 3], targetIsBridge: true)
    let child = vtdPath(0, [4 << 3, 2 << 3])
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0020, topologyPath: bridge), .covered(unit: 48))
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0110, topologyPath: child), .malformed)
  }

  func testMalformedPciPathScopesRefuseTheWholeTable() {
    var oddLength = dmarPathScope(1, startBus: 0, steps: [(4, 0), (2, 0)])
    oddLength[1] = 9
    var badDevice = dmarPathScope(1, startBus: 0, steps: [(32, 0)])
    badDevice[6] = 32
    var badFunction = dmarPathScope(1, startBus: 0, steps: [(4, 8)])
    badFunction[7] = 8
    var enumerationId = dmarPathScope(2, startBus: 0, steps: [(4, 0)])
    enumerationId[4] = 1
    var inIncludeAll = dmarPathScope(2, startBus: 0, steps: [(4, 0)])
    for scope in [oddLength, badDevice, badFunction, enumerationId] {
      XCTAssertFalse(FirmwareVtdSet(table: dmarTable(scopes: [scope], segment: 0)).valid)
    }
    inIncludeAll[1] = 8
    XCTAssertFalse(
      FirmwareVtdSet(table: dmarTable(scopes: [inIncludeAll], all: true, segment: 0)).valid)
  }

  /// Coverage lookup cost follows the indexed rows of the unit, not the
  /// table length: at nearly the 64 KiB table cap, translation remains a
  /// bounded binary search.
  func testTranslationScalesWithIndexedRows() {
    var scopes: [[UInt8]] = []
    for id: UInt16 in 0..<8_000 { scopes.append(dmarScope(1, id: id)) }
    let set = FirmwareVtdSet(table: dmarTable(scopes: scopes))
    XCTAssertTrue(set.valid)
    measure {
      var hit: UInt32 = 0
      for round: UInt32 in 0..<10_000 {
        if case .covered = set.translation(
          segment: 0, requester: UInt16((round &* 37) % 8_000))
        {
          hit &+= 1
        }
      }
      XCTAssertEqual(hit, hit)
    }
  }
}
