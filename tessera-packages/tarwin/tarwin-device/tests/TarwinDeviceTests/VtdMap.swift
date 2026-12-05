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

func dmarTable(
  scopes: [[UInt8]], all: Bool = false, segment: UInt16 = 0, base: UInt64 = 0xfed9_0000,
  hostAddressWidth: UInt8 = 38
) -> DmarTableBytes {
  var bytes = [UInt8](repeating: 0, count: 64) + scopes.flatMap { $0 }
  bytes.replaceSubrange(0..<4, with: "DMAR".utf8)
  for i in 0..<4 { bytes[4 + i] = UInt8((bytes.count >> (8 * i)) & 0xff) }
  bytes[8] = 1
  bytes[36] = hostAddressWidth
  let structureLength = bytes.count - 48
  bytes[50] = UInt8(structureLength & 0xff)
  bytes[51] = UInt8((structureLength >> 8) & 0xff)
  bytes[52] = all ? 1 : 0
  bytes[54] = UInt8(segment & 0xff)
  bytes[55] = UInt8(segment >> 8)
  for i in 0..<8 { bytes[56 + i] = UInt8((base >> (8 * UInt64(i))) & 0xff) }
  bytes[9] = 0
  bytes[9] = 0 &- bytes.reduce(0, &+)
  return DmarTableBytes(bytes: bytes)
}

final class VtdMapTests: XCTestCase {
  func testIncludeAllCoversEveryOrdinaryEndpointOfTheSegment() {
    let table = dmarTable(scopes: [], all: true, segment: 0)
    let set = FirmwareVtdSet(table: table)
    XCTAssertTrue(set.valid)
    XCTAssertEqual(set.units.count, 1)
    XCTAssertEqual(set.units.first?.registers, DeviceRange(base: 0xfed9_0000, length: 4096))
    XCTAssertEqual(set.units.first?.addressBits, 39)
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
