import KCore
import TarwinDevice
import XCTest

struct IvrsTableBytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

func ivrsU16(_ value: UInt16) -> [UInt8] {
  [UInt8(value & 0xff), UInt8(value >> 8)]
}

func ivrsBlock(
  type: UInt8 = 0x11, flags: UInt8 = 1 << 4, base: UInt64 = 0xfeb8_0000,
  segment: UInt16 = 0, _ entries: [UInt8]
) -> [UInt8] {
  let header = type == 0x10 ? 24 : 40
  var bytes = [UInt8](repeating: 0, count: header)
  bytes[0] = type
  bytes[1] = flags
  bytes.replaceSubrange(2..<4, with: ivrsU16(UInt16(header + entries.count)))
  for i in 0..<8 { bytes[8 + i] = UInt8(base >> (8 * UInt64(i)) & 0xff) }
  bytes.replaceSubrange(16..<18, with: ivrsU16(segment))
  return bytes + entries
}

func ivrsTable(_ blocks: [[UInt8]]) -> IvrsTableBytes {
  var bytes = [UInt8](repeating: 0, count: 48) + blocks.flatMap { $0 }
  bytes.replaceSubrange(0..<4, with: "IVRS".utf8)
  for i in 0..<4 { bytes[4 + i] = UInt8(bytes.count >> (8 * i) & 0xff) }
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return IvrsTableBytes(bytes: bytes)
}

func ivrsAll() -> [UInt8] { [1, 0, 0, 0] }

func ivrsSelect(_ id: UInt16, setting: UInt8 = 0) -> [UInt8] {
  [2] + ivrsU16(id) + [setting]
}

func ivrsAliasSelect(_ id: UInt16, alias: UInt16) -> [UInt8] {
  [0x42] + ivrsU16(id) + [0, 0] + ivrsU16(alias) + [0]
}

func ivrsRange(_ first: UInt16, _ last: UInt16) -> [UInt8] {
  [3] + ivrsU16(first) + [0] + [4] + ivrsU16(last) + [0]
}

func ivrsAliasRange(_ first: UInt16, _ last: UInt16, alias: UInt16) -> [UInt8] {
  [0x43] + ivrsU16(first) + [0, 0] + ivrsU16(alias) + [0]
    + [4] + ivrsU16(last) + [0]
}

func ivrsSpecial(_ variety: UInt8, _ handle: UInt8, alias: UInt16, setting: UInt8 = 0)
  -> [UInt8]
{
  [0x48, 0, 0, setting, handle] + ivrsU16(alias) + [variety]
}

func ivrsRawBlock(_ type: UInt8, length: Int) -> [UInt8] {
  var block = [UInt8](repeating: 0, count: length)
  block[0] = type
  block.replaceSubrange(2..<4, with: ivrsU16(UInt16(length)))
  return block
}

final class IvrsMapTests: XCTestCase {
  func testDirectAndRangedCoverageTranslateTheDeviceTableIndex() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([ivrsBlock(ivrsRange(0x0008, 0x00ff) + ivrsSelect(0x0300))]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.count, 1)
    XCTAssertEqual(set.units.first?.unit, 48)
    XCTAssertEqual(set.units.first?.registers, DeviceRange(base: 0xfeb8_0000, length: 0x4000))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0010), .translated(unit: 48, requester: 0x0010))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0300), .translated(unit: 48, requester: 0x0300))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0007), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0100), .untranslated)
    XCTAssertEqual(set.translation(segment: 1, requester: 0x0010), .untranslated)
  }

  func testInclusiveRangeReachesTheLastRequester() {
    let set = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(ivrsRange(0xfff0, 0xffff))]))
    XCTAssertEqual(set.translation(segment: 0, requester: 0xffff), .translated(unit: 48, requester: 0xffff))
    XCTAssertEqual(set.translation(segment: 0, requester: 0xffef), .untranslated)
  }

  func testSelectAndRangeAliasesNameTheSharedDeviceTableIndex() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([
        ivrsBlock(ivrsAliasSelect(0x0420, alias: 0x0400) + ivrsAliasRange(0x0500, 0x05ff, alias: 0x04ff))
      ]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0420), .translated(unit: 48, requester: 0x0400))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0510), .translated(unit: 48, requester: 0x04ff))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0600), .untranslated)
  }

  /// Duplicate endpoint coverage is ambiguous exactly for the duplicated
  /// requester; a neighbouring validated endpoint does not inherit the fault.
  func testDuplicateCoverageFailsOnlyTheAmbiguousRequester() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([ivrsBlock(ivrsSelect(0x0010) + ivrsSelect(0x0010) + ivrsSelect(0x0011))]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0010), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0011), .translated(unit: 48, requester: 0x0011))
  }

  /// Overlapping ranges fail only their intersection: the portions exactly
  /// one firmware range covers keep their own validated translation.
  func testOverlappingRangesFailOnlyTheirIntersection() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([
        ivrsBlock(ivrsRange(0x0010, 0x002f) + ivrsRange(0x0020, 0x003f) + ivrsSelect(0x0040))
      ]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0010), .translated(unit: 48, requester: 0x0010))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0020), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x002f), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0030), .translated(unit: 48, requester: 0x0030))
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0040), .translated(unit: 48, requester: 0x0040))
  }

  /// The all-endpoints entry is idempotent in the scanner's order. Before an
  /// endpoint entry it makes that endpoint ambiguous; after it, the endpoint
  /// has already supplied the coverage.
  func testAllEndpointsKeepsTheScannerOrder() {
    let before = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(ivrsAll() + ivrsSelect(5))]))
    XCTAssertEqual(before.translation(segment: 0, requester: 5), .malformed)
    XCTAssertEqual(before.translation(segment: 0, requester: 6), .translated(unit: 48, requester: 6))

    let after = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(ivrsSelect(5) + ivrsAll())]))
    XCTAssertEqual(after.translation(segment: 0, requester: 5), .translated(unit: 48, requester: 5))
    XCTAssertEqual(after.translation(segment: 0, requester: 6), .translated(unit: 48, requester: 6))

    let rangeAfter = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(ivrsAll() + ivrsRange(7, 8))]))
    XCTAssertEqual(rangeAfter.translation(segment: 0, requester: 7), .malformed)
    let rangeBefore = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(ivrsRange(7, 8) + ivrsAll())]))
    XCTAssertEqual(rangeBefore.translation(segment: 0, requester: 7), .translated(unit: 48, requester: 7))
  }

  /// A nonzero endpoint setting is unsafe for the device it names, not for
  /// unrelated endpoints whose entries the platform validates cleanly.
  func testPassThroughSettingFailsOnlyTheNamedEndpoint() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([ivrsBlock(ivrsSelect(5, setting: 1) + ivrsSelect(6))]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 5), .malformed)
    XCTAssertEqual(set.translation(segment: 0, requester: 6), .translated(unit: 48, requester: 6))
  }

  /// A device-table index firmware assigns to an interrupt source is explicit
  /// non-endpoint use, even when endpoint entries also cover neighbouring functions.
  func testInterruptSourceIndexIsNotEndpointCoverage() {
    let set = FirmwareIvrsSet(
      table: ivrsTable([ivrsBlock(ivrsAll() + ivrsSpecial(1, 0x21, alias: 0x00a0))]))
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x00a0), .untranslated)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x00a1), .translated(unit: 48, requester: 0x00a1))
  }

  /// Legacy and extended descriptions of one unit agree, while two distinct
  /// units claiming one requester make that requester ambiguous.
  func testMultipleDescriptionsMustAgreeOnOneUnit() {
    let agreeing = FirmwareIvrsSet(
      table: ivrsTable([
        ivrsBlock(type: 0x10, ivrsAll()),
        ivrsBlock(type: 0x11, ivrsAll()),
      ]))
    XCTAssertTrue(agreeing.valid)
    XCTAssertEqual(agreeing.translation(segment: 0, requester: 5), .translated(unit: 48, requester: 5))

    let disagreeing = FirmwareIvrsSet(
      table: ivrsTable([
        ivrsBlock(type: 0x10, base: 0xfeb8_0000, ivrsAll()),
        ivrsBlock(type: 0x11, base: 0xfec8_0000, ivrsAll()),
      ]))
    XCTAssertTrue(disagreeing.valid)
    XCTAssertEqual(disagreeing.translation(segment: 0, requester: 5), .malformed)
  }

  func testMalformedTableRefusesEveryRequester() {
    let table = ivrsTable([ivrsBlock(ivrsSelect(0x0010))])
    var bytes = table.bytes
    bytes[20] ^= 0xff
    let set = FirmwareIvrsSet(table: IvrsTableBytes(bytes: bytes))
    XCTAssertFalse(set.valid)
    XCTAssertEqual(set.translation(segment: 0, requester: 0x0010), .malformed)
    XCTAssertEqual(set.translation(segment: 1, requester: 0), .malformed)
  }

  /// Unsafe firmware structure is never partially trusted: unity-mapped
  /// memory blocks, unknown device entries and unterminated ranges all make
  /// the complete table malformed rather than only their nearest endpoint.
  func testUnsafeStructureRefusesTheWholeTable() {
    for blocks in [
      [ivrsBlock(ivrsSelect(0x0010)), ivrsRawBlock(0x20, length: 32)],
      [ivrsBlock(ivrsSelect(0x0010) + [0x30, 0, 0, 0])],
      [ivrsBlock([3] + ivrsU16(0x0010) + [0])],
    ] {
      let set = FirmwareIvrsSet(table: ivrsTable(blocks))
      XCTAssertFalse(set.valid)
      XCTAssertEqual(set.translation(segment: 0, requester: 0x0010), .malformed)
    }
  }

  /// The indexed resolver and the per-requester scanner are two views of the
  /// same conservative table shape: coverage, aliases and refusal agree.
  func testAgreesWithThePerRequesterReader() {
    let table = ivrsTable([
      ivrsBlock(
        ivrsRange(0x0008, 0x00ff)
          + ivrsSelect(0x0300)
          + ivrsAliasSelect(0x0420, alias: 0x0400)
          + ivrsAliasRange(0x0500, 0x05ff, alias: 0x04ff)
          + ivrsSpecial(1, 0x21, alias: 0x00a0))
    ])
    let set = FirmwareIvrsSet(table: table)
    for requester: UInt16 in [
      0, 7, 8, 0x10, 0xa0, 0xff, 0x100, 0x300, 0x420, 0x510, 0x5ff, 0x600, 0xffff,
    ] {
      let indexed = set.translation(segment: 0, requester: requester)
      let direct = firmwareAmdVi(table, segment: 0, requester: requester) { _ in true }
      switch (indexed, direct) {
      case (.translated(_, let deviceIndex), .some(let unit)):
        XCTAssertEqual(deviceIndex, unit.requester, "requester \(requester)")
        XCTAssertEqual(unit.registers.base, 0xfeb8_0000)
      case (.untranslated, .none), (.malformed, .none):
        break
      default:
        XCTFail("requester \(requester): indexed \(indexed) disagrees with the direct reader")
      }
    }
  }

  /// Coverage lookup follows the normalized row index, not the original
  /// table length: at thousands of endpoint rows translation stays a bounded
  /// binary search per IVHD block.
  func testTranslationScalesWithIndexedRows() {
    var entries: [UInt8] = []
    for id: UInt16 in 0..<8_000 { entries += ivrsSelect(id) }
    let set = FirmwareIvrsSet(table: ivrsTable([ivrsBlock(entries)]))
    XCTAssertTrue(set.valid)
    measure {
      var hit: UInt32 = 0
      for round: UInt32 in 0..<10_000 {
        if case .translated = set.translation(
          segment: 0, requester: UInt16((round &* 37) % 8_000))
        {
          hit &+= 1
        }
      }
      XCTAssertEqual(hit, 10_000)
    }
  }
}
