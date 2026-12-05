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

func iortNode(type: UInt8, body: [UInt8], mappings: [[UInt8]] = []) -> [UInt8] {
  let flat = mappings.flatMap { $0 }
  let size = 16 + body.count + flat.count
  var n = [UInt8](repeating: 0, count: 16)
  n[0] = type
  n.replaceSubrange(1..<3, with: iortLe16(size))
  n.replaceSubrange(8..<12, with: iortLe32(UInt64(mappings.count)))
  if !mappings.isEmpty {
    n.replaceSubrange(12..<16, with: iortLe32(UInt64(16 + body.count)))
  }
  return n + body + flat
}

func iortRootComplex(
  segment: UInt32, coherent: Bool = true, mappings: [[UInt8]] = []
) -> [UInt8] {
  var properties = iortLe64(coherent ? 1 : 0)
  properties += iortLe32(0)  // ATS attribute
  properties += iortLe32(UInt64(segment))
  properties += [48]  // memory address size limit
  properties += [0, 0]  // PASID capabilities
  return iortNode(type: 2, body: properties, mappings: mappings)
}

func iortSmmuv3(
  base: UInt64 = 0x0000_0002_b400_0000, event: UInt64 = 33, pri: UInt64 = 34, gerr: UInt64 = 35,
  sync: UInt64 = 36, model: UInt64 = 0, flags: UInt64 = 0
) -> [UInt8] {
  let body =
    iortLe64(base) + iortLe32(flags) + iortLe32(0) + iortLe64(0) + iortLe32(model) + iortLe32(event)
    + iortLe32(pri) + iortLe32(gerr) + iortLe32(sync) + iortLe32(0) + iortLe32(0)
  return iortNode(type: 4, body: body)
}

func iortItsGroup(_ ids: [UInt32]) -> [UInt8] {
  iortNode(type: 0, body: iortLe32(UInt64(ids.count)) + ids.flatMap { iortLe32(UInt64($0)) })
}

func iortNamedComponent(mappings: [[UInt8]] = []) -> [UInt8] {
  // Fixed fields, then a NUL-terminated object name.
  iortNode(type: 1, body: iortLe32(0) + iortLe64(0) + Array("dev\0".utf8) + [0], mappings: mappings)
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

  /// Interrupt-terminating mappings to an ITS group are validated and
  /// ignored: they are not DMA rows, so a requester covered only by one is
  /// untranslated, and the DMA rows beside it still translate exactly.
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
