import KCore
import TarwinDevice
import XCTest

private struct Table: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)] }
private func le32(_ v: UInt64) -> [UInt8] {
  (0..<4).map { UInt8(v >> (8 * UInt64($0)) & 0xff) }
}
private func le64(_ v: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(v >> (8 * UInt64($0)) & 0xff) }
}

/// One ID mapping entry: input base, count, output base, table-relative
/// reference of the output node, flags.
private func mapping(
  _ inputBase: UInt64, _ count: UInt64, _ outputBase: UInt64, _ reference: Int, flags: UInt64 = 0
) -> [UInt8] {
  le32(inputBase) + le32(count) + le32(outputBase) + le32(UInt64(reference)) + le32(flags)
}

private func node(type: UInt8, body: [UInt8], mappings: [[UInt8]] = []) -> [UInt8] {
  let flat = mappings.flatMap { $0 }
  let size = 16 + body.count + flat.count
  var n = [UInt8](repeating: 0, count: 16)
  n[0] = type
  n.replaceSubrange(1..<3, with: le16(size))
  n.replaceSubrange(8..<12, with: le32(UInt64(mappings.count)))
  if !mappings.isEmpty {
    n.replaceSubrange(12..<16, with: le32(UInt64(16 + body.count)))
  }
  return n + body + flat
}

private func rootComplex(
  segment: UInt32, coherent: Bool = true, mappings: [[UInt8]] = []
) -> [UInt8] {
  var properties = le64(coherent ? 1 : 0)
  properties += le32(0)  // ATS attribute
  properties += le32(UInt64(segment))
  properties += [48]  // memory address size limit
  properties += [0, 0]  // PASID capabilities
  return node(type: 2, body: properties, mappings: mappings)
}

private func smmuv3(
  base: UInt64 = 0x0000_0002_b400_0000, event: UInt64 = 33, pri: UInt64 = 34, gerr: UInt64 = 35,
  sync: UInt64 = 36, model: UInt64 = 0, flags: UInt64 = 0
) -> [UInt8] {
  let body =
    le64(base) + le32(flags) + le32(0) + le64(0) + le32(model) + le32(event) + le32(pri)
    + le32(gerr) + le32(sync) + le32(0) + le32(0)
  return node(type: 4, body: body)
}

private func itsGroup(_ ids: [UInt32]) -> [UInt8] {
  node(type: 0, body: le32(UInt64(ids.count)) + ids.flatMap { le32(UInt64($0)) })
}

/// Assemble nodes in order after the 48-byte table header, with the exact
/// length and the checksum the ACPI root requires.
private func iort(_ nodes: [[UInt8]]) -> Table {
  var bytes = [UInt8](repeating: 0, count: 48) + nodes.flatMap { $0 }
  bytes.replaceSubrange(0..<4, with: "IORT".utf8)
  bytes.replaceSubrange(4..<8, with: le32(UInt64(bytes.count)))
  bytes.replaceSubrange(36..<40, with: le32(UInt64(nodes.count)))
  bytes.replaceSubrange(40..<44, with: le32(48))
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return Table(bytes: bytes)
}

/// The table-relative start offsets of nodes assembled in the same order.
private func starts(of nodes: [[UInt8]]) -> [Int] {
  var result: [Int] = []
  var at = 48
  for n in nodes {
    result.append(at)
    at += n.count
  }
  return result
}

final class IortTests: XCTestCase {
  private func find(
    _ t: Table, _ requester: UInt16, segment: UInt16 = 0, reserved: Bool = true
  ) -> FirmwareSmmuv3? {
    firmwareIortSmmuv3(t, segment: segment, requester: requester) { _ in reserved }
  }

  /// Root complex first, then the unit: the ordinary two-node machine.
  private func machine(
    segment: UInt32 = 0, inputBase: UInt64 = 0, count: UInt64 = 0x1_0000, outputBase: UInt64 = 0,
    coherent: Bool = true, extra: [[UInt8]] = [], rcFirst: Bool = true
  ) -> (Table, Int) {
    // The mapping's output reference is the unit's start: 48 plus the root
    // complex node's length when it leads, 48 plus zero when it does not.
    let rcLength = 35 + 20
    let smmuAt = rcFirst ? 48 + rcLength : 48
    let rc = rootComplex(
      segment: segment, coherent: coherent,
      mappings: [mapping(inputBase, count, outputBase, smmuAt)])
    let smmu = smmuv3()
    let nodes = rcFirst ? [rc, smmu] + extra : [smmu, rc] + extra
    return (iort(nodes), smmuAt)
  }

  func testCoveredRequesterArrivesUnderItsMappedStream() {
    let (t, _) = machine(inputBase: 0x100, count: 0x100, outputBase: 0x40_0000)
    let found = find(t, 0x0110)
    XCTAssertEqual(
      found?.registers, DeviceRange(base: 0x0000_0002_b400_0000, length: 0x2_0000))
    XCTAssertEqual(found?.streamId, 0x40_0010)
    XCTAssertEqual(found?.coherent, true)
    XCTAssertEqual(found?.eventGsiv, 33)
    XCTAssertEqual(found?.priGsiv, 34)
    XCTAssertEqual(found?.gerrGsiv, 35)
    XCTAssertEqual(found?.syncGsiv, 36)
  }

  func testRangeEndpointsAndUncoveredRequesters() {
    let (t, _) = machine(inputBase: 0x100, count: 0x100, outputBase: 0)
    XCTAssertNotNil(find(t, 0x0100), "first in range")
    XCTAssertNotNil(find(t, 0x01ff), "last in range")
    XCTAssertNil(find(t, 0x00ff), "below the range")
    XCTAssertNil(find(t, 0x0200), "above the range")
    XCTAssertNil(find(t, 0x0100, segment: 1), "another segment")
  }

  func testUnitOrderAndCoherencyAndReservation() {
    let (leading, _) = machine(rcFirst: false)
    XCTAssertNotNil(find(leading, 0x55), "unit before the root complex in the table")
    let (incoherent, _) = machine(coherent: false)
    XCTAssertEqual(find(incoherent, 0x55)?.coherent, false)
    let (t, _) = machine()
    XCTAssertNil(find(t, 0x55, reserved: false), "registers the memory map does not reserve")
  }

  func testInterruptTerminatingMappingsAreIgnoredForDma() {
    // A second mapping of the same input range to an ITS group is the
    // ordinary MSI path of real tables and must not shadow the DMA mapping.
    let rcLength = 35 + 40
    let itsAt = 48 + rcLength + 68
    let smmuAt = 48 + rcLength
    let its = itsGroup([0])
    let rc = rootComplex(
      segment: 0,
      mappings: [
        mapping(0, 0x1_0000, 0, itsAt),
        mapping(0, 0x1_0000, 0, smmuAt),
      ])
    let t = iort([rc, smmuv3(), its])
    XCTAssertEqual(find(t, 0x99)?.streamId, 0x99)
  }

  func testSingleMappingMatchesExactlyOneId() {
    let rcLength = 35 + 20
    let smmuAt = 48 + rcLength
    let rc = rootComplex(
      segment: 0, mappings: [mapping(0x43, 0, 0x9000, smmuAt, flags: 1)])
    let t = iort([rc, smmuv3()])
    XCTAssertEqual(find(t, 0x43)?.streamId, 0x9000)
    XCTAssertNil(find(t, 0x44), "a single mapping is not a range")
  }

  func testMalformedTablesAreRefused() {
    let (good, smmuAt) = machine(inputBase: 0, count: 0x1_0000, outputBase: 0)
    XCTAssertNotNil(find(good, 7))
    var corrupt = good
    corrupt.bytes[60] ^= 1
    XCTAssertNil(find(corrupt, 7), "checksum")
    XCTAssertNil(find(Table(bytes: Array(good.bytes.dropLast())), 7), "truncated")
    // Every truncation of the valid table is refused.
    for count in 0..<good.bytes.count {
      var cut = Table(bytes: Array(good.bytes.prefix(count)))
      if count >= 48 {
        cut.bytes.replaceSubrange(4..<8, with: le32(UInt64(count)))
        cut.bytes[9] = 0
        cut.bytes[9] = 0 &- cut.bytes.reduce(0, &+)
      }
      XCTAssertNil(find(cut, 7), "length \(count)")
    }
    _ = smmuAt
  }

  func testUnsafeOrUnsupportedDescriptionsAreRefused() {
    // Two DMA mappings covering the same requester are ambiguous.
    let rcLen2 = 35 + 40
    let smmuAt2 = 48 + rcLen2
    let ambiguous = iort([
      rootComplex(
        segment: 0,
        mappings: [
          mapping(0, 0x1_0000, 0, smmuAt2),
          mapping(0x8000, 0x8000, 0, smmuAt2),
        ]),
      smmuv3(),
    ])
    XCTAssertNil(find(ambiguous, 0x9000), "covered twice")
    XCTAssertNotNil(find(ambiguous, 0x100), "covered once")

    // A mapping whose output is not in the table.
    let rcLen = 35 + 20
    let dangling = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48 + rcLen + 400)]),
      smmuv3(),
    ])
    XCTAssertNil(find(dangling, 3), "output reference outside the table")

    // A mapping to the root complex itself chains translation.
    let selfish = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48)]),
      smmuv3(),
    ])
    XCTAssertNil(find(selfish, 3), "mapping to a non-translating node")

    // An SMMUv1/v2 node anywhere refuses the table.
    var v2 = node(type: 3, body: [UInt8](repeating: 0, count: 40))
    v2[1] = UInt8((16 + 40) & 0xff)
    let (base, _) = machine(extra: [v2])
    XCTAssertNil(find(base, 3), "a unit the kernel cannot drive")

    // Unknown node types refuse the table.
    let mystery = node(type: 0x70, body: [0, 0, 0, 0])
    let (withMystery, _) = machine(extra: [mystery])
    XCTAssertNil(find(withMystery, 3), "unknown node type")

    // A vendor-model unit's quirks are not implemented here.
    let rcLenV = 35 + 20
    let vendor = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48 + rcLenV)]),
      smmuv3(model: 2),
    ])
    XCTAssertNil(find(vendor, 3), "vendor-specific model")

    // Misaligned or unreserved-shape units refuse.
    let misaligned = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48 + rcLenV)]),
      smmuv3(base: 0x0000_0002_b400_0800),
    ])
    XCTAssertNil(find(misaligned, 3), "misaligned base")

    // Reserved flag bits of the unit refuse.
    let flagged = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48 + rcLenV)]),
      smmuv3(flags: 0x20),
    ])
    XCTAssertNil(find(flagged, 3), "unknown unit flags")

    // Reserved flag bits of a mapping refuse.
    let badMapping = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, 48 + rcLenV, flags: 2)]),
      smmuv3(),
    ])
    XCTAssertNil(find(badMapping, 3), "unknown mapping flags")

    // An empty range matches nothing and refuses the table.
    let empty = iort([
      rootComplex(segment: 0, mappings: [mapping(0, 0, 0, 48 + rcLenV)]),
      smmuv3(),
    ])
    XCTAssertNil(find(empty, 3), "zero-length range")
  }

  func testTwoSegmentsSelectTheirOwnComplex() {
    // Two complexes, one unit each; the requester exists in both segments.
    let rcLen = 35 + 20
    let firstSmmuAt = 48 + rcLen
    let secondSmmuAt = 48 + rcLen + 68 + rcLen
    let rc0 = rootComplex(segment: 0, mappings: [mapping(0, 0x1_0000, 0, firstSmmuAt)])
    let rc1 = rootComplex(segment: 1, mappings: [mapping(0, 0x1_0000, 0x7000, secondSmmuAt)])
    let t = iort([rc0, smmuv3(), rc1, smmuv3(base: 0x0000_0002_b500_0000)])
    XCTAssertEqual(find(t, 0x20, segment: 0)?.streamId, 0x20)
    XCTAssertEqual(find(t, 0x20, segment: 1)?.streamId, 0x7020)
    XCTAssertEqual(
      find(t, 0x20, segment: 1)?.registers, DeviceRange(base: 0x0000_0002_b500_0000, length: 0x2_0000))
  }
}
