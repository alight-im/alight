import XCTest

@testable import TarwinNetIPv6

/// On-link prefix inventory and gateway behavior of the fixed-memory
/// Ethernet route table: canonical-form admission, reference-counted
/// duplicate declaration, longest-prefix probing and gateway validation.
final class EthernetRouteTableTests: XCTestCase {
  private final class Storage {
    let words: UnsafeMutableBufferPointer<UInt64>
    init(capacity: Int) {
      words = .allocate(capacity: EthernetRouteTable.storageWords(capacity: capacity)!)
    }
    deinit { words.deallocate() }
  }

  private let key: (UInt64, UInt64) = (0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210)

  private func format(_ storage: Storage, capacity: Int) -> EthernetRouteTable {
    EthernetRouteTable(formatting: storage.words, capacity: capacity, key: key)!
  }

  private func v6(_ high: UInt64, _ low: UInt64 = 0) -> NetAddress {
    NetAddress(v6High: high, low: low)
  }

  func testFormatAndAttachRoundTrip() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    guard let attached = EthernetRouteTable(attaching: storage.words) else {
      return XCTFail("a formatted table attaches to its storage")
    }
    XCTAssertEqual(attached.count, 1)
    XCTAssertTrue(attached.contains(prefix: v6(0x2001_0db8_0000_0000), length: 32))
  }

  func testNonCanonicalPrefixIsRefused() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    // Host bits set below a /32 boundary: not the canonical spelling.
    XCTAssertFalse(table.add(prefix: v6(0x2001_0db8_0000_0001), length: 32))
    XCTAssertEqual(table.count, 0)
  }

  func testLengthOutsideAddressWidthIsRefused() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    XCTAssertFalse(table.add(prefix: v6(0), length: 129))
    XCTAssertFalse(table.add(prefix: NetAddress(v4: 0), length: 33))
    XCTAssertFalse(table.add(prefix: v6(0), length: -1))
  }

  func testDuplicateDeclarationIsReferenceCounted() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let prefix = v6(0x2001_0db8_0000_0000)
    XCTAssertTrue(table.add(prefix: prefix, length: 32))
    XCTAssertTrue(table.add(prefix: prefix, length: 32))
    XCTAssertEqual(table.count, 1)
    XCTAssertTrue(table.remove(prefix: prefix, length: 32))
    XCTAssertTrue(table.contains(prefix: prefix, length: 32))
    XCTAssertTrue(table.remove(prefix: prefix, length: 32))
    XCTAssertFalse(table.contains(prefix: prefix, length: 32))
    XCTAssertEqual(table.count, 0)
  }

  func testRemoveOfUndeclaredPrefixIsRefused() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertFalse(table.remove(prefix: v6(0x2001_0db8_0000_0000), length: 48))
    XCTAssertFalse(table.remove(prefix: v6(0x2001_0db9_0000_0000), length: 32))
  }

  func testFullTableRefusesNewPrefixes() {
    let storage = Storage(capacity: 2)
    let table = format(storage, capacity: 2)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db9_0000_0000), length: 32))
    XCTAssertFalse(table.add(prefix: v6(0x2001_0dba_0000_0000), length: 32))
    // A duplicate declaration of a held prefix is not a new entry.
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertEqual(table.count, 2)
  }

  func testLongestCoveringLengthWins() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 48))
    XCTAssertTrue(table.add(prefix: v6(0x2001_0000_0000_0000), length: 24))
    let destination = v6(0x2001_0db8_0000_0000, 7)
    XCTAssertEqual(table.onLinkLength(destination), 48)
  }

  func testUncoveredDestinationHasNoOnLinkLength() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertNil(table.onLinkLength(v6(0x2001_0db9_0000_0000, 1)))
  }

  func testNonCoveringLongerPrefixDoesNotMatch() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    // A /48 of a different subnet must not cover the probe.
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0001_0000), length: 48))
    XCTAssertEqual(table.onLinkLength(v6(0x2001_0db8_0000_0000, 7)), 32)
  }

  func testIPv4PrefixesAndLengths() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    XCTAssertTrue(table.add(prefix: NetAddress(v4: 0x0a00_0000), length: 8))
    XCTAssertTrue(table.add(prefix: NetAddress(v4: 0x0a01_0000), length: 16))
    XCTAssertEqual(table.onLinkLength(NetAddress(v4: 0x0a01_0203)), 16)
    XCTAssertEqual(table.onLinkLength(NetAddress(v4: 0x0a02_0203)), 8)
    XCTAssertNil(table.onLinkLength(NetAddress(v4: 0x0b00_0001)))
  }

  func testZeroLengthPrefixCoversEverythingOfItsFamily() {
    let storage = Storage(capacity: 8)
    let table = format(storage, capacity: 8)
    XCTAssertTrue(table.add(prefix: v6(0), length: 0))
    XCTAssertEqual(table.onLinkLength(v6(0x2001_0db8_0000_0000, 1)), 0)
  }

  func testGatewaySetReadAndClear() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    XCTAssertNil(table.gateway(.v6))
    let gateway = NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)
    XCTAssertTrue(table.setGateway(family: .v6, gateway))
    XCTAssertEqual(table.gateway(.v6), gateway)
    XCTAssertTrue(table.setGateway(family: .v6, nil))
    XCTAssertNil(table.gateway(.v6))
  }

  func testGatewayValidationRefusesNonUnicastAndWrongFamily() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let multicast = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    XCTAssertFalse(table.setGateway(family: .v6, multicast))
    XCTAssertFalse(table.setGateway(family: .v6, NetAddress(v6High: 0, low: 1)))
    XCTAssertFalse(table.setGateway(family: .v6, NetAddress(v4: 0x0a00_0001)))
    XCTAssertFalse(table.setGateway(family: .v4, NetAddress(v6High: 0xfe80_0000_0000_0000, low: 1)))
    XCTAssertNil(table.gateway(.v6))
    XCTAssertNil(table.gateway(.v4))
  }

  func testIPv4Gateway() {
    let storage = Storage(capacity: 4)
    let table = format(storage, capacity: 4)
    let gateway = NetAddress(v4: 0x0a00_0001)
    XCTAssertTrue(table.setGateway(family: .v4, gateway))
    XCTAssertEqual(table.gateway(.v4), gateway)
  }

  func testCapacityOfOneHoldsOnePrefix() {
    let storage = Storage(capacity: 1)
    let table = format(storage, capacity: 1)
    XCTAssertTrue(table.add(prefix: v6(0x2001_0db8_0000_0000), length: 32))
    XCTAssertFalse(table.add(prefix: v6(0x2001_0db9_0000_0000), length: 32))
  }
}

/// Strict UTF-8 interface identities held inline, never allocating.
final class InterfaceNameTests: XCTestCase {
  private func name(_ bytes: [UInt8]) -> InterfaceName? {
    bytes.withPacketBytes { InterfaceName($0) }
  }

  func testEmptyName() {
    let empty = InterfaceName()
    XCTAssertTrue(empty.isEmpty)
    XCTAssertEqual(empty.count, 0)
    XCTAssertEqual(empty, name([])!)
  }

  func testAsciiRoundTrip() {
    let bytes = Array("en0".utf8)
    guard let name = name(bytes) else { return XCTFail("ASCII is valid UTF-8") }
    XCTAssertEqual(name.count, 3)
    XCTAssertEqual(name[0], UInt8(ascii: "e"))
    XCTAssertEqual(name[1], UInt8(ascii: "n"))
    XCTAssertEqual(name[2], UInt8(ascii: "0"))
    XCTAssertTrue(bytes.withPacketBytes { name.equals($0) })
  }

  func testLimitIsThirtyTwoBytes() {
    XCTAssertNotNil(name(Array(repeating: UInt8(ascii: "a"), count: 32)))
    XCTAssertNil(name(Array(repeating: UInt8(ascii: "a"), count: 33)))
  }

  func testMultibyteSequencesAreAccepted() {
    // U+00E9 é (2 bytes), U+20AC € (3 bytes), U+1F600 😀 (4 bytes).
    XCTAssertNotNil(name([0xc3, 0xa9]))
    XCTAssertNotNil(name([0xe2, 0x82, 0xac]))
    XCTAssertNotNil(name([0xf0, 0x9f, 0x98, 0x80]))
  }

  func testTruncatedSequencesAreRefused() {
    XCTAssertNil(name([0xc3]))
    XCTAssertNil(name([0xe2, 0x82]))
    XCTAssertNil(name([0xf0, 0x9f, 0x98]))
  }

  func testLoneContinuationBytesAreRefused() {
    XCTAssertNil(name([0x80]))
    XCTAssertNil(name([0x61, 0xbf]))
  }

  func testOverlongAndOutOfRangeAreRefused() {
    // Overlong two-byte forms start below 0xc2.
    XCTAssertNil(name([0xc0, 0x80]))
    XCTAssertNil(name([0xc1, 0x80]))
    // U+D800 surrogate half is not scalar UTF-8.
    XCTAssertNil(name([0xed, 0xa0, 0x80]))
    // Beyond U+10FFFF.
    XCTAssertNil(name([0xf4, 0x90, 0x80, 0x80]))
    XCTAssertNil(name([0xf5, 0x80, 0x80, 0x80]))
  }

  func testBoundaryScalarValuesAreAccepted() {
    // U+FFFF, the last three-byte scalar, and U+10FFFF, the last scalar.
    XCTAssertNotNil(name([0xef, 0xbf, 0xbf]))
    XCTAssertNotNil(name([0xf4, 0x8f, 0xbf, 0xbf]))
    // U+0800, first of the three-byte range without the 0xe0 restriction.
    XCTAssertNotNil(name([0xe0, 0xa0, 0x80]))
    XCTAssertNil(name([0xe0, 0x9f, 0x80]))
  }

  func testEqualityIsExact() {
    let bytes = Array("bridge0".utf8)
    let first = name(bytes)!
    XCTAssertTrue(bytes.withPacketBytes { first.equals($0) })
    XCTAssertFalse(Array("bridge1".utf8).withPacketBytes { first.equals($0) })
    XCTAssertFalse(Array("bridge".utf8).withPacketBytes { first.equals($0) })
    XCTAssertEqual(first, name(bytes)!)
    XCTAssertNotEqual(first, name(Array("bridge1".utf8))!)
  }

  func testEqualNamesWithPaddingAreEqualValues() {
    // Trailing bytes past count are zero in the words, so a short and a
    // long spelling never compare equal while equal spellings always do.
    let short = name(Array("a".utf8))!
    let long = name(Array("ab".utf8))!
    XCTAssertNotEqual(short, long)
  }
}
