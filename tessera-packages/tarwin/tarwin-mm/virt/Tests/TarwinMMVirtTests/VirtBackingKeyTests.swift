import TarwinMMVirt
import XCTest

final class VirtBackingKeyTests: XCTestCase {
  func testBackingNamespacesMakeCoincidentNumericStorageUnequal() {
    let frame = VirtBackingIdentity(object: 1, page: 0, backing: .residentFrame(7))
    let compressed = VirtBackingIdentity(
      object: 2, page: 0,
      backing: .compressedBlock(segment: 1, serial: 2, slot: 7))
    let swap = VirtBackingIdentity(object: 3, page: 0, backing: .swapSlot(7, nonce: 2))
    let legacy = VirtBackingIdentity(object: 4, page: 0, backing: 7)

    XCTAssertNotEqual(frame, compressed)
    XCTAssertNotEqual(frame, swap)
    XCTAssertNotEqual(frame, legacy)
    XCTAssertNotEqual(compressed, swap)
    XCTAssertTrue(frame.valid)
    XCTAssertTrue(compressed.valid)
    XCTAssertTrue(swap.valid)
    XCTAssertTrue(legacy.valid)
  }

  func testTypedBackingEqualityIgnoresTheLogicalObjectEntry() {
    let key = VirtBackingKey.compressedBlock(segment: 41, serial: 99, slot: 3)
    let first = VirtBackingIdentity(object: 71, page: 2, backing: key)
    let alias = VirtBackingIdentity(object: 88, page: 0, backing: key)
    let reusedSlot = VirtBackingIdentity(
      object: 71, page: 2,
      backing: .compressedBlock(segment: 41, serial: 100, slot: 3))
    XCTAssertEqual(first, alias)
    XCTAssertNotEqual(first, reusedSlot)
  }

  func testSwapNonceAndPagerLeasePartsAreExact() {
    let oldSwap = VirtBackingKey.swapSlot(4, nonce: 10)
    let newSwap = VirtBackingKey.swapSlot(4, nonce: 11)
    XCTAssertNotEqual(oldSwap, newSwap)

    let lease = VirtBackingKey.pagerLease(token: 7, physical: 0x1000)
    let otherFrame = VirtBackingKey.pagerLease(token: 7, physical: 0x2000)
    XCTAssertNotEqual(lease, otherFrame)
    XCTAssertEqual(VirtBackingKey.inactive.kind, .inactive)
  }
}
