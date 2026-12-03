import KCore
import TarwinDevice
import XCTest

private struct Table: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

final class IvrsTests: XCTestCase {
  private func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
  private func block(
    type: UInt8 = 0x11, flags: UInt8 = 1 << 4, base: UInt64 = 0xfeb8_0000, segment: UInt16 = 0,
    _ entries: [UInt8]
  ) -> [UInt8] {
    let header = type == 0x10 ? 24 : 40
    var b = [UInt8](repeating: 0, count: header)
    b[0] = type
    b[1] = flags
    b.replaceSubrange(2..<4, with: u16(UInt16(header + entries.count)))
    for i in 0..<8 { b[8 + i] = UInt8(base >> (8 * UInt64(i)) & 0xff) }
    b.replaceSubrange(16..<18, with: u16(segment))
    return b + entries
  }
  private func table(_ blocks: [[UInt8]]) -> Table {
    var bytes = [UInt8](repeating: 0, count: 48) + blocks.flatMap { $0 }
    bytes.replaceSubrange(0..<4, with: "IVRS".utf8)
    for i in 0..<4 { bytes[4 + i] = UInt8(bytes.count >> (8 * i) & 0xff) }
    bytes[9] = 0 &- bytes.reduce(0, &+)
    return Table(bytes: bytes)
  }
  private func select(_ id: UInt16, setting: UInt8 = 0) -> [UInt8] { [2] + u16(id) + [setting] }
  private func range(_ first: UInt16, _ last: UInt16) -> [UInt8] {
    [3] + u16(first) + [0] + [4] + u16(last) + [0]
  }
  private func find(_ t: Table, _ requester: UInt16, segment: UInt16 = 0) -> FirmwareAmdVi? {
    firmwareAmdVi(t, segment: segment, requester: requester) { _ in true }
  }

  func testUnitCoveringTheRequesterIsFound() {
    let t = table([block(range(0x0008, 0x00ff) + select(0x0300))])
    let unit = find(t, 0x0010)
    XCTAssertEqual(unit?.registers, DeviceRange(base: 0xfeb8_0000, length: 0x4000))
    XCTAssertEqual(unit?.ats, true)
    XCTAssertEqual(unit?.requester, 0x0010)
    XCTAssertNotNil(find(t, 0x0300))
    XCTAssertNil(find(t, 0x0007), "below the range")
    XCTAssertNil(find(t, 0x0100), "above the range")
    XCTAssertNil(find(t, 0x0010, segment: 1), "another segment")
    XCTAssertNil(
      firmwareAmdVi(t, segment: 0, requester: 0x0010) { _ in false },
      "registers the memory map does not reserve")
    XCTAssertEqual(find(table([block(flags: 0, [1, 0, 0, 0])]), 0x1234)?.ats, false)
  }

  func testAliasNamesTheDeviceTableEntry() {
    let aliased: [UInt8] = [0x42] + u16(0x0420) + [0, 0] + u16(0x0400) + [0]
    let ranged: [UInt8] = [0x43] + u16(0x0500) + [0, 0] + u16(0x04ff) + [0] + [4] + u16(0x05ff) + [0]
    let t = table([block(aliased + ranged)])
    XCTAssertEqual(find(t, 0x0420)?.requester, 0x0400)
    XCTAssertEqual(find(t, 0x0510)?.requester, 0x04ff)
  }

  func testTwoUnitsAndTwoDescriptionsOfOneUnit() {
    let t = table([
      block(base: 0xfeb8_0000, range(0x0000, 0x7fff)),
      block(base: 0xfec8_0000, range(0x8000, 0xffff)),
    ])
    XCTAssertEqual(find(t, 0x0100)?.registers.base, 0xfeb8_0000)
    XCTAssertEqual(find(t, 0x8100)?.registers.base, 0xfec8_0000)
    let both = table([block(type: 0x10, [1, 0, 0, 0]), block(type: 0x11, [1, 0, 0, 0])])
    XCTAssertNotNil(find(both, 5))
    let disagree = table([
      block(type: 0x10, base: 0xfeb8_0000, [1, 0, 0, 0]),
      block(type: 0x11, base: 0xfec8_0000, [1, 0, 0, 0]),
    ])
    XCTAssertNil(find(disagree, 5), "two units claim the requester")
  }

  func testIncompleteOrUnsafeDescriptionsAreRefused() {
    let good = table([block(select(0x0010))])
    XCTAssertNotNil(find(good, 0x0010))
    var corrupt = good
    corrupt.bytes[50] ^= 1
    XCTAssertNil(find(corrupt, 0x0010), "checksum")
    XCTAssertNil(find(Table(bytes: Array(good.bytes.dropLast())), 0x0010), "truncated")
    XCTAssertNil(find(table([block(select(0x0010, setting: 1))]), 0x0010), "passes INIT through")
    XCTAssertNil(find(table([block(select(0x0010) + select(0x0010))]), 0x0010), "listed twice")
    XCTAssertNil(find(table([block([3] + u16(8) + [0])]), 0x0010), "range never closed")
    XCTAssertNil(find(table([block([4] + u16(8) + [0])]), 0x0008), "range never opened")
    XCTAssertNil(find(table([block(select(0x0010) + [0x30, 0, 0, 0])]), 0x0010), "unknown entry")
    XCTAssertNil(find(table([block(base: 0xfeb8_1000, select(0x0010))]), 0x0010), "misaligned")
    // The requester is the unit's interrupt controller, not a device.
    let special: [UInt8] = [0x48, 0, 0, 0, 0x21] + u16(0x00a0) + [1]
    XCTAssertNil(find(table([block([1, 0, 0, 0] + special)]), 0x00a0))
    XCTAssertNotNil(find(table([block([1, 0, 0, 0] + special)]), 0x00a1))
    // A unity-mapped block anywhere refuses the table.
    var unity = [UInt8](repeating: 0, count: 32)
    unity[0] = 0x20
    unity[2] = 32
    XCTAssertNil(find(table([block(select(0x0010)), unity]), 0x0010))
    // Every truncation of a valid table is refused.
    for count in 0..<good.bytes.count {
      var cut = Table(bytes: Array(good.bytes.prefix(count)))
      if count >= 10 {
        for i in 0..<4 { cut.bytes[4 + i] = UInt8(count >> (8 * i) & 0xff) }
        cut.bytes[9] = 0
        cut.bytes[9] = 0 &- cut.bytes.reduce(0, &+)
      }
      XCTAssertNil(find(cut, 0x0010), "length \(count)")
    }
  }
}
