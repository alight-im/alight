import KCore
import TarwinDevice
import XCTest

struct IortTableBytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

func iortLe16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
func iortLe32(_ v: UInt64) -> [UInt8] {
  (0..<4).map { UInt8(v >> (8 * UInt64($0)) & 0xff) }
}
func iortLe64(_ v: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(v >> (8 * UInt64($0)) & 0xff) }
}

/// One ID mapping entry: input base, count, output base, table-relative
/// reference of the output node, flags.
func iortMapping(
  _ inputBase: UInt64, _ count: UInt64, _ outputBase: UInt64, _ reference: Int, flags: UInt64 = 0
) -> [UInt8] {
  iortLe32(inputBase) + iortLe32(count) + iortLe32(outputBase) + iortLe32(UInt64(reference))
    + iortLe32(flags)
}

func iortNode(type: UInt8, revision: UInt8 = 0, body: [UInt8], mappings: [[UInt8]] = []) -> [UInt8] {
  let flat = mappings.flatMap { $0 }
  let size = 16 + body.count + flat.count
  var n = [UInt8](repeating: 0, count: 16)
  n[0] = type
  n[3] = revision
  n.replaceSubrange(1..<3, with: iortLe16(size))
  n.replaceSubrange(8..<12, with: iortLe32(UInt64(mappings.count)))
  if !mappings.isEmpty {
    n.replaceSubrange(12..<16, with: iortLe32(UInt64(16 + body.count)))
  }
  return n + body + flat
}

func iortRootComplex(
  segment: UInt32, coherent: Bool = true, ats: UInt64 = 0, memoryAddressSizeLimit: UInt8 = 48,
  pasidCapabilities: UInt16 = 0, revision: UInt8 = 0, flags: UInt64 = 0,
  mappings: [[UInt8]] = []
) -> [UInt8] {
  var properties = iortLe64(coherent ? 1 : 0)
  properties += iortLe32(ats)
  properties += iortLe32(UInt64(segment))
  properties += [memoryAddressSizeLimit]
  properties += [UInt8(pasidCapabilities & 0xff), UInt8(pasidCapabilities >> 8)]
  if revision >= 4 { properties += [0] + iortLe32(flags) }
  return iortNode(type: 2, revision: revision, body: properties, mappings: mappings)
}

func iortSmmuv3(
  base: UInt64 = 0x0000_0002_b400_0000, event: UInt64 = 33, pri: UInt64 = 34, gerr: UInt64 = 35,
  sync: UInt64 = 36, model: UInt64 = 0, flags: UInt64 = 0, proximity: UInt64 = 0,
  deviceIdMappingIndex: UInt64 = 0
) -> [UInt8] {
  let body =
    iortLe64(base) + iortLe32(flags) + iortLe32(0) + iortLe64(0) + iortLe32(model) + iortLe32(event)
    + iortLe32(pri) + iortLe32(gerr) + iortLe32(sync) + iortLe32(proximity)
    + iortLe32(deviceIdMappingIndex)
  return iortNode(type: 4, body: body)
}

func iortItsGroup(_ ids: [UInt32]) -> [UInt8] {
  iortNode(type: 0, body: iortLe32(UInt64(ids.count)) + ids.flatMap { iortLe32(UInt64($0)) })
}

func iortNamedComponent(
  name: String = "dev", nodeFlags: UInt64 = 0, memoryProperties: UInt64 = 0,
  memoryAddressSizeLimit: UInt8 = 48, mappings: [[UInt8]] = []
) -> [UInt8] {
  // Node flags, memory properties and the address-size limit, then a
  // NUL-terminated object name.
  iortNode(
    type: 1,
    body: iortLe32(nodeFlags) + iortLe64(memoryProperties) + [memoryAddressSizeLimit]
      + Array(name.utf8) + [0],
    mappings: mappings)
}

/// Assemble nodes in order after the 48-byte table header, with the exact
/// length and the checksum the ACPI root requires.
func iortTable(_ nodes: [[UInt8]]) -> IortTableBytes {
  var bytes = [UInt8](repeating: 0, count: 48) + nodes.flatMap { $0 }
  bytes.replaceSubrange(0..<4, with: "IORT".utf8)
  bytes.replaceSubrange(4..<8, with: iortLe32(UInt64(bytes.count)))
  bytes.replaceSubrange(36..<40, with: iortLe32(UInt64(nodes.count)))
  bytes.replaceSubrange(40..<44, with: iortLe32(48))
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return IortTableBytes(bytes: bytes)
}

/// The table-relative start offsets of nodes assembled in the same order.
func iortStarts(of nodes: [[UInt8]]) -> [Int] {
  var result: [Int] = []
  var at = 48
  for n in nodes {
    result.append(at)
    at += n.count
  }
  return result
}

/// Build nodes whose mapping references are correct table-relative offsets.
/// The builder runs twice: once with dummy offsets to measure node sizes,
/// once with the real starts, which are stable because a mapping entry's
/// size never depends on the reference it carries.
func iortAssemble(_ make: ([Int]) -> [[UInt8]]) -> (IortTableBytes, [Int]) {
  let sizing = make(Array(repeating: 0, count: 256))
  let starts = iortStarts(of: sizing)
  return (iortTable(make(starts)), starts)
}

final class IortMapTests: XCTestCase {
  /// The ordinary machine: one root complex whose whole requester space
  /// maps to one SMMUv3, streams equal to requesters.
  private func machine(
    segment: UInt32 = 0, inputBase: UInt64 = 0, count: UInt64 = 0x1_0000, outputBase: UInt64 = 0,
    coherent: Bool = true
  ) -> (IortTableBytes, Int) {
    let (table, starts) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: segment, coherent: coherent,
          mappings: [iortMapping(inputBase, count, outputBase, starts[1])]),
        iortSmmuv3(),
      ]
    }
    return (table, starts[1])
  }

  func testCoveredRequesterTranslatesToExactStream() {
    let (table, unit) = machine()
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.count, 1)
    XCTAssertEqual(set.rootComplexes.count, 1)
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x0813), .stream(unit: UInt64(unit), streamId: 0x0813))
    XCTAssertEqual(set.translation(segment: 0, requester: 0xffff), .stream(unit: UInt64(unit), streamId: 0xffff))
  }

  /// The displacement, not the requester, moves the stream: a row whose
  /// output base differs from its input base shifts every covered
  /// identifier by the same offset.
  func testOutputDisplacementIsExact() {
    let (table, unit) = machine(inputBase: 0x100, count: 0x20, outputBase: 0x8000)
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x100), .stream(unit: UInt64(unit), streamId: 0x8000))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x118), .stream(unit: UInt64(unit), streamId: 0x8018))
    XCTAssertEqual(set.translation(segment: 0, requester: 0xff), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x120), .untranslated)
  }

  func testSingleMappingCoversExactlyItsInputBase() {
    let (table, starts) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0, mappings: [iortMapping(0x4000, 0xffff, 0x200, starts[1], flags: 1)]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x4000), .stream(unit: UInt64(starts[1]), streamId: 0x200))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x4001), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x3fff), .untranslated)
  }

  /// Two rows can deliver two requesters as one stream: they are aliases
  /// the composition must group, and both must answer the same identity.
  func testCoincidentStreamsAnswerTheSameIdentity() {
    let (table, starts) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x10, 0x8000, starts[1]),
            iortMapping(0x10, 0x10, 0x8000, starts[1]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .stream(unit: UInt64(starts[1]), streamId: 0x8000))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x10), .stream(unit: UInt64(starts[1]), streamId: 0x8000))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x8), .stream(unit: UInt64(starts[1]), streamId: 0x8008))
  }

  func testSegmentWithoutARootComplexIsUntranslated() {
    let (table, _) = machine(segment: 3)
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .untranslated)
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0), .unrouted)
    XCTAssertNotEqual(set.translation(segment: 3, requester: 0), .untranslated)
  }

  func testOverlappingInputCoverageRefusesTheWholeRootComplex() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x20, 0x8000, starts[1]),
            iortMapping(0x10, 0x20, 0x9000, starts[1]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0xffff), .malformed)
  }

  /// Adjacent rows are not overlapping: touching coverage boundaries are
  /// the ordinary way firmware describes a dense requester space.
  func testAdjacentRowsAreNotOverlapping() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x10, 0x8000, starts[1]),
            iortMapping(0x10, 0x10, 0x9000, starts[1]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    guard case .stream = set.translation(segment: 0, requester: 0x10) else {
      return XCTFail("adjacent rows must translate")
    }
  }

  func testOutputStreamOverflowRefusesTheRootComplex() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [iortMapping(0, 0x20, 0xffff_fff0, starts[1])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .malformed)
  }

  func testMalformedTableRefusesEverything() {
    let (table, _) = machine()
    var bytes = table.bytes
    bytes[20] ^= 0xff  // the checksum no longer matches
    let set = FirmwareIortSet(table: IortTableBytes(bytes: bytes))
    XCTAssertFalse(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .malformed)
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0), .malformed)
  }

  func testSmmuv1NodeRefusesTheWholeTable() {
    let (table, _) = machine()
    // Append a bare SMMUv1/v2 node — a unit this kernel cannot drive — to
    // the otherwise valid machine.
    var bytes = table.bytes
    bytes += iortNode(type: 3, body: [UInt8](repeating: 0, count: 20))
    bytes.replaceSubrange(4..<8, with: iortLe32(UInt64(bytes.count)))
    bytes.replaceSubrange(36..<40, with: iortLe32(3))
    bytes[9] = 0
    bytes[9] = 0 &- bytes.reduce(0, &+)
    let set = FirmwareIortSet(table: IortTableBytes(bytes: bytes))
    XCTAssertFalse(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .malformed)
  }

  func testChainedTranslationTargetRefusesTheTable() {
    // A mapping whose output is a named component chains translation.
    let (table, _) = iortAssemble { starts in
      [
        iortNamedComponent(),
        iortSmmuv3(),
        iortRootComplex(segment: 0, mappings: [iortMapping(0, 0x100, 0, starts[0])]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertFalse(set.valid)
  }

  /// Interrupt-terminating mappings to an ITS group are validated as their
  /// own evidence: they are not DMA rows, so a requester covered only by one
  /// is untranslated for DMA, and the DMA rows beside it still translate
  /// exactly.
  func testItsMappingsAreNotDmaRows() {
    let (table, starts) = iortAssemble { starts in
      [
        iortItsGroup([0]),
        iortSmmuv3(),
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x100, 0, starts[0]),  // interrupts
            iortMapping(0, 0x100, 0x4000, starts[1]),  // DMA
          ]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x42), .stream(unit: UInt64(starts[1]), streamId: 0x4042))
  }

  /// ITS groups and interrupt rows are indexed once with the immutable table.
  /// The same input range may carry interrupt and DMA mappings, while output
  /// displacement follows the mapping row exactly.
  func testItsGroupInterruptRowsTranslateExactOutputIds() {
    let (table, starts) = iortAssemble { starts in
      [
        iortItsGroup([3, 4]),
        iortSmmuv3(),
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0x100, 0x20, 0x8000, starts[0]),
            iortMapping(0x100, 0x20, 0x4000, starts[1]),
          ]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(
      set.itsGroups, [FirmwareIortItsGroup(offset: UInt64(starts[0]), identifiers: [3, 4])])
    XCTAssertEqual(set.rootComplexes[0].interruptRows.count, 1)
    XCTAssertFalse(set.rootComplexes[0].interruptRowsMalformed)
    XCTAssertEqual(
      set.interruptTranslation(segment: 0, requester: 0x100),
      .output(itsGroup: UInt64(starts[0]), outputId: 0x8000))
    XCTAssertEqual(
      set.interruptTranslation(segment: 0, requester: 0x112),
      .output(itsGroup: UInt64(starts[0]), outputId: 0x8012))
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0xff), .unrouted)
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0x120), .unrouted)
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0x112), .stream(unit: UInt64(starts[1]), streamId: 0x4012))
    XCTAssertEqual(set.itsGroup(at: UInt64(starts[0]))?.identifiers, [3, 4])
    XCTAssertNil(set.itsGroup(at: UInt64(starts[1])))
  }

  /// A single interrupt mapping covers exactly its input base; its output is
  /// exact rather than displaced by ignored count bits.
  func testSingleInterruptMappingCoversExactlyItsInputBase() {
    let (table, starts) = iortAssemble { starts in
      [
        iortItsGroup([7]),
        iortSmmuv3(),
        iortRootComplex(
          segment: 0,
          mappings: [iortMapping(0x42, 0xffff, 0x9000, starts[0], flags: 1)]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(
      set.interruptTranslation(segment: 0, requester: 0x42),
      .output(itsGroup: UInt64(starts[0]), outputId: 0x9000))
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0x41), .unrouted)
    XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0x43), .unrouted)
  }

  /// Ambiguity or impossible arithmetic inside interrupt coverage refuses
  /// interrupt routing only. Exact DMA rows beside the malformed interrupt
  /// evidence remain usable rather than losing device isolation evidence.
  func testMalformedInterruptRowsRefuseRoutingWithoutDiscardingDmaRows() {
    for overflowing in [true, false] {
      let (table, starts) = iortAssemble { starts in
        let malformedInterrupt = overflowing
          ? iortMapping(0, 0x20, 0xffff_fff0, starts[0])
          : iortMapping(0x10, 0x20, 0x9000, starts[0])
        return [
          iortItsGroup([0]),
          iortSmmuv3(),
          iortRootComplex(
            segment: 0,
            mappings: [
              iortMapping(0, 0x20, 0x8000, starts[0]),
              malformedInterrupt,
              iortMapping(0, 0x100, 0x4000, starts[1]),
            ]),
        ]
      }
      let set = FirmwareIortSet(table: table)
      XCTAssertTrue(set.valid)
      XCTAssertTrue(set.rootComplexes[0].interruptRowsMalformed)
      XCTAssertTrue(set.rootComplexes[0].interruptRows.isEmpty)
      XCTAssertEqual(set.interruptTranslation(segment: 0, requester: 0), .malformed)
      XCTAssertEqual(
        set.translation(segment: 0, requester: 0x42), .stream(unit: UInt64(starts[1]), streamId: 0x4042))
    }
  }

  /// Fixed root-complex and unit-node fields are part of immutable
  /// enumeration evidence even before feature composition interprets their
  /// architectural bits.
  func testRootAndUnitFixedFieldsArePreserved() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0, ats: 5, memoryAddressSizeLimit: 52, pasidCapabilities: 0x14,
          mappings: [iortMapping(0, 0x100, 0, starts[1])]),
        iortSmmuv3(flags: 3, proximity: 9, deviceIdMappingIndex: 7),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.rootComplexes[0].memoryProperties, 1)
    XCTAssertEqual(set.rootComplexes[0].atsAttribute, 5)
    XCTAssertEqual(set.rootComplexes[0].memoryAddressSizeLimit, 52)
    XCTAssertEqual(set.rootComplexes[0].pasidCapabilities, 0x14)
    XCTAssertEqual(set.units[0].flags, 3)
    XCTAssertEqual(set.units[0].proximityDomain, 9)
    XCTAssertEqual(set.units[0].deviceIdMappingIndex, 7)
  }

  /// Revision-four root-complex flags are architecture-defined evidence,
  /// not padding. Earlier revisions report zero because the field is absent.
  func testRevisionFourRootFlagsArePreserved() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0, revision: 4, flags: 1,
          mappings: [iortMapping(0, 0x100, 0, starts[1])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.rootComplexes[0].flags, 1)
  }

  /// ATS attribute bits above the three support bits, PASID capability
  /// bits above the five-bit width and unknown revision-four flags are not
  /// feature evidence the kernel may ignore.
  func testUndefinedRootComplexFeatureBitsRefuseTheTable() {
    let cases: [(ats: UInt64, pasid: UInt16, flags: UInt64)] = [
      (8, 0, 0),
      (0, 0x20, 0),
      (0, 0, 2),
    ]
    for (ats, pasid, flags) in cases {
      let (table, _) = iortAssemble { starts in
        [
          iortRootComplex(
            segment: 0, ats: ats, pasidCapabilities: pasid, revision: 4, flags: flags,
            mappings: [iortMapping(0, 0x100, 0, starts[1])]),
          iortSmmuv3(),
        ]
      }
      XCTAssertFalse(FirmwareIortSet(table: table).valid)
    }
  }

  /// A named component is platform-device DMA evidence in its own right:
  /// the object name and fixed fields are exact, input lookup is indexed,
  /// and the complete output intervals are available for conservative
  /// attachment when the device binding cannot name the input identifier.
  func testNamedComponentPublishesExactStreamEvidence() {
    let name = "\\_SB_.DEV0"
    let (table, starts) = iortAssemble { starts in
      [
        iortNamedComponent(
          name: name, nodeFlags: 3, memoryProperties: (UInt64(2) << 32) | 1,
          mappings: [
            iortMapping(0x20, 1, 0xa0, starts[1], flags: 1),
            iortMapping(4, 0x10, 0x80, starts[1]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.namedComponents.count, 1)
    let component = set.namedComponents[0]
    XCTAssertEqual(component.offset, UInt64(starts[0]))
    XCTAssertEqual(component.objectName, Array(name.utf8))
    XCTAssertEqual(component.nodeFlags, 3)
    XCTAssertEqual(component.memoryProperties, (UInt64(2) << 32) | 1)
    XCTAssertEqual(component.memoryAddressSizeLimit, 48)
    XCTAssertTrue(component.coherent)
    XCTAssertFalse(component.malformed)
    XCTAssertEqual(component.rows.count, 2)
    XCTAssertEqual(component.translation(for: 4), .stream(unit: UInt64(starts[1]), streamId: 0x80))
    XCTAssertEqual(component.translation(for: 0x13), .stream(unit: UInt64(starts[1]), streamId: 0x8f))
    XCTAssertEqual(component.translation(for: 0x14), .untranslated)
    XCTAssertEqual(component.translation(for: 0x20), .stream(unit: UInt64(starts[1]), streamId: 0xa0))
    XCTAssertEqual(component.translation(for: 0x21), .untranslated)
    XCTAssertEqual(
      component.streamRanges,
      [
        FirmwareIortStreamRange(unit: UInt64(starts[1]), outputBase: 0x80, count: 0x10),
        FirmwareIortStreamRange(unit: UInt64(starts[1]), outputBase: 0xa0, count: 1),
      ])
  }

  /// Object-name lookup is byte exact and indexed. A nearly similar name is
  /// a different firmware object, never a normalized alias.
  func testNamedComponentObjectLookupIsByteExact() {
    let name = "\\_SB_.DEV0"
    let (table, starts) = iortAssemble { starts in
      [
        iortNamedComponent(name: name, mappings: [iortMapping(0, 1, 0x40, starts[1])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertEqual(set.namedComponent(forObjectName: Array(name.utf8))?.offset, UInt64(starts[0]))
    XCTAssertNil(set.namedComponent(forObjectName: Array("\\_SB_.dev0".utf8)))
    XCTAssertNil(set.namedComponent(forObjectName: Array("\\_SB_.DEV0\0".utf8)))
  }

  /// Duplicate object names make firmware's platform-device association
  /// ambiguous. The table is refused rather than arbitrarily choosing the
  /// first node's stream evidence.
  func testDuplicateNamedComponentObjectNamesRefuseTheTable() {
    let (table, _) = iortAssemble { starts in
      [
        iortNamedComponent(name: "same", mappings: [iortMapping(0, 1, 0x40, starts[2])]),
        iortNamedComponent(name: "same", mappings: [iortMapping(0, 1, 0x80, starts[2])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertFalse(set.valid)
    XCTAssertTrue(set.namedComponents.isEmpty)
    XCTAssertNil(set.namedComponent(forObjectName: Array("same".utf8)))
  }

  /// Overlapping input coverage poisons only the component whose rows are
  /// ambiguous; unrelated PCI evidence in the same validated table remains
  /// exact. Malformed components publish no partial rows or output ranges.
  func testOverlappingNamedComponentRowsRefuseOnlyThatComponent() {
    let (table, starts) = iortAssemble { starts in
      [
        iortNamedComponent(
          mappings: [
            iortMapping(0, 0x20, 0x8000, starts[2]),
            iortMapping(0x10, 0x20, 0x9000, starts[2]),
          ]),
        iortRootComplex(segment: 0, mappings: [iortMapping(0, 0x100, 0x1000, starts[2])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.namedComponents.count, 1)
    XCTAssertTrue(set.namedComponents[0].malformed)
    XCTAssertTrue(set.namedComponents[0].rows.isEmpty)
    XCTAssertTrue(set.namedComponents[0].streamRanges.isEmpty)
    XCTAssertEqual(set.namedComponents[0].translation(for: 0), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .stream(unit: UInt64(starts[2]), streamId: 0x1000))
  }

  /// Interrupt mappings beside a named component are validated and indexed
  /// without becoming DMA rows, exactly as they are beside a root complex.
  func testNamedComponentItsMappingsAreNotDmaRows() {
    let (table, starts) = iortAssemble { starts in
      [
        iortItsGroup([0]),
        iortNamedComponent(
          mappings: [
            iortMapping(0, 0x10, 0, starts[0]),
            iortMapping(0, 0x10, 0x4000, starts[2]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.namedComponents.count, 1)
    XCTAssertFalse(set.namedComponents[0].malformed)
    XCTAssertEqual(
      set.namedComponents[0].streamRanges,
      [FirmwareIortStreamRange(unit: UInt64(starts[2]), outputBase: 0x4000, count: 0x10)])
    XCTAssertEqual(
      set.namedComponents[0].interruptTranslation(for: 4),
      .output(itsGroup: UInt64(starts[0]), outputId: 4))
    XCTAssertEqual(set.namedComponents[0].interruptTranslation(for: 0x10), .unrouted)
  }

  /// A component already unusable as device evidence publishes no interrupt
  /// rows either: routing evidence must not grant authority through a binding
  /// the table cannot associate with one platform device.
  func testMalformedNamedComponentDoesNotExposeInterruptRows() {
    let (table, _) = iortAssemble { starts in
      [
        iortItsGroup([0]),
        iortNamedComponent(
          name: "",
          mappings: [
            iortMapping(0, 1, 0x80, starts[0]),
            iortMapping(0, 1, 0x40, starts[2]),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.namedComponents.count, 1)
    XCTAssertTrue(set.namedComponents[0].malformed)
    XCTAssertTrue(set.namedComponents[0].rows.isEmpty)
    XCTAssertTrue(set.namedComponents[0].interruptRows.isEmpty)
    XCTAssertEqual(set.namedComponents[0].interruptTranslation(for: 0), .malformed)
  }

  /// An empty object name is terminated but cannot be associated with one
  /// ACPI namespace device; invalid memory-access evidence likewise makes
  /// the component unusable without discarding the rest of the table.
  func testUnusableNamedComponentEvidencePublishesNoRows() {
    let (table, starts) = iortAssemble { starts in
      [
        iortNamedComponent(name: "", memoryProperties: 0, mappings: [iortMapping(0, 1, 0x40, starts[2])]),
        iortNamedComponent(memoryProperties: 0, mappings: [iortMapping(0, 1, 0x80, starts[2])]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.namedComponents.count, 2)
    XCTAssertTrue(set.namedComponents[0].malformed)
    XCTAssertTrue(set.namedComponents[0].rows.isEmpty)
    XCTAssertFalse(set.namedComponents[1].malformed)
    XCTAssertEqual(
      set.namedComponents[1].streamRanges,
      [FirmwareIortStreamRange(unit: UInt64(starts[2]), outputBase: 0x80, count: 1)])
  }

  /// Every reserved or architecturally undefined bit of a named component's
  /// fixed evidence is fail-closed: malformed evidence never becomes stream
  /// authority merely because the row bytes beside it look plausible.
  func testUndefinedNamedComponentFixedBitsRefuseStreams() {
    let cases: [(nodeFlags: UInt64, memoryProperties: UInt64)] = [
      (0x40, 0),  // outside stall/PASID-width node flags
      (0, 2),  // cache coherency is zero or one
      (0, UInt64(1) << 40),  // first reserved memory-properties byte
      (0, UInt64(0x10) << 32),  // undefined allocation hint bit
      (0, UInt64(0x08) << 56),  // undefined memory-attribute bit
    ]
    for (nodeFlags, memoryProperties) in cases {
      let (table, _) = iortAssemble { starts in
        [
          iortNamedComponent(
            nodeFlags: nodeFlags, memoryProperties: memoryProperties,
            mappings: [iortMapping(0, 1, 0x40, starts[1])]),
          iortSmmuv3(),
        ]
      }
      let set = FirmwareIortSet(table: table)
      XCTAssertFalse(set.valid)
      XCTAssertTrue(set.namedComponents.isEmpty)
    }
  }

  func testDuplicateSegmentRefusesTheTable() {
    let (table, _) = iortAssemble { starts in
      [
        iortSmmuv3(),
        iortRootComplex(segment: 0, mappings: [iortMapping(0, 0x100, 0, starts[0])]),
        iortRootComplex(segment: 0, mappings: [iortMapping(0, 0x100, 0, starts[0])]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertFalse(set.valid)
  }

  /// Two root complexes translate their own segments independently; the
  /// same requester number means nothing across segments.
  func testSegmentsAreIndependent() {
    let (table, starts) = iortAssemble { starts in
      [
        iortSmmuv3(),
        iortRootComplex(segment: 0, mappings: [iortMapping(0, 0x100, 0x1000, starts[0])]),
        iortRootComplex(segment: 1, mappings: [iortMapping(0x100, 0x100, 0x2000, starts[0])]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0), .stream(unit: UInt64(starts[0]), streamId: 0x1000))
    XCTAssertEqual(set.translation(segment: 1, requester: 0), .untranslated)
    XCTAssertEqual(set.translation(segment: 1, requester: 0x100), .stream(unit: UInt64(starts[0]), streamId: 0x2000))
  }

  /// The indexed resolver and the per-requester reader are two views of one
  /// table format: every requester must agree between them.
  func testAgreesWithThePerRequesterReader() {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x10, 0x8000, starts[1]),
            iortMapping(0x20, 0x10, 0x9000, starts[1]),
            iortMapping(0x40, 1, 0xa000, starts[1], flags: 1),
          ]),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    for requester: UInt32 in [0, 7, 0xf, 0x10, 0x1f, 0x20, 0x2f, 0x30, 0x40, 0x41, 0xffff] {
      let indexed = set.translation(segment: 0, requester: requester)
      let direct = firmwareIortSmmuv3(table, segment: 0, requester: UInt16(requester)) { _ in true }
      switch (indexed, direct) {
      case (.stream(_, let stream), .some(let found)):
        XCTAssertEqual(stream, found.streamId, "requester \(requester)")
      case (.untranslated, .none):
        break
      default:
        XCTFail("requester \(requester): indexed \(indexed) disagrees with the direct reader")
      }
    }
  }

  /// Interrupt routing uses the same bounded indexed representation at the
  /// per-node mapping cap; lookup does not scan firmware nodes or rows.
  func testInterruptTranslationScalesWithRowsNotNodes() {
    let (table, starts) = iortAssemble { starts in
      var mappings: [[UInt8]] = []
      for row in 0..<256 {
        mappings.append(iortMapping(UInt64(row * 0x100), 0x100, UInt64(row * 0x100), starts[1]))
      }
      return [
        iortRootComplex(segment: 0, mappings: mappings),
        iortItsGroup([0]),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(
      set.interruptTranslation(segment: 0, requester: 0xffff),
      .output(itsGroup: UInt64(starts[1]), outputId: 0xffff))
    measure {
      var hit: UInt32 = 0
      for round: UInt32 in 0..<10_000 {
        if case .output(_, let output) = set.interruptTranslation(
          segment: 0, requester: (round &* 97) & 0xffff)
        {
          hit &+= output & 1
        }
      }
      XCTAssertEqual(hit, hit)
    }
  }

  /// Lookup cost follows the rows of one root complex, not the machine:
  /// translation stays indexed as the table grows.
  func testTranslationScalesWithRowsNotNodes() {
    let (table, starts) = iortAssemble { starts in
      // 256 rows of 256 requesters each: the per-node mapping cap.
      var mappings: [[UInt8]] = []
      for row in 0..<256 {
        mappings.append(iortMapping(UInt64(row * 0x100), 0x100, UInt64(row * 0x100), starts[1]))
      }
      return [
        iortRootComplex(segment: 0, mappings: mappings),
        iortSmmuv3(),
      ]
    }
    let set = FirmwareIortSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(
      set.translation(segment: 0, requester: 0xffff), .stream(unit: UInt64(starts[1]), streamId: 0xffff))
    measure {
      var hit: UInt32 = 0
      for round: UInt32 in 0..<10_000 {
        if case .stream(_, let stream) = set.translation(
          segment: 0, requester: (round &* 97) & 0xffff)
        {
          hit &+= stream & 1
        }
      }
      XCTAssertEqual(hit, hit)
    }
  }
}
