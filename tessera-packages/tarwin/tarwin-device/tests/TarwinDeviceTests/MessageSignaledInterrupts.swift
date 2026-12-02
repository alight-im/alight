import TarwinDevice
import XCTest

private func configReader(_ bytes: [UInt8]) -> (UInt32, UInt32) -> UInt32? {
  { offset, width in
    guard width == 1 || width == 2 || width == 4,
      width == 1 || offset % width == 0,
      offset < UInt32(bytes.count), UInt64(offset) + UInt64(width) <= UInt64(bytes.count)
    else { return nil }
    var value: UInt32 = 0
    for byte in 0..<width {
      value |= UInt32(bytes[Int(offset + byte)]) << (byte * 8)
    }
    return value
  }
}

private func put16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
  bytes[offset] = UInt8(value & 0xff)
  bytes[offset + 1] = UInt8((value >> 8) & 0xff)
}

private func put32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[offset + index] = UInt8((value >> (index * 8)) & 0xff) }
}

private func inventory(
  _ bytes: [UInt8], bars: [PciBarExtent] = []
) -> Result<MessageSignaledInterruptInventory, MessageInterruptInventoryRejection> {
  MessageSignaledInterruptInventory.inspect(read: configReader(bytes), bars: bars)
}

final class MessageSignaledInterruptTests: XCTestCase {
  func testStatusWithoutCapabilitiesIgnoresPointerAndUnknownBytes() {
    var bytes = [UInt8](repeating: 0xff, count: 256)
    put16(&bytes, 0x06, 0)  // capabilities-list bit clear
    bytes[0x34] = 0x40
    switch inventory(bytes) {
    case .success(let inventory):
      XCTAssertNil(inventory.msi)
      XCTAssertNil(inventory.msix)
    case .failure(let rejection):
      XCTFail("unexpected rejection \(rejection)")
    }
  }

  func testMsiXInventoryDecodesExactTableAndPendingPlacement() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x11
    bytes[0x41] = 0
    put16(&bytes, 0x42, 2047)  // 2,048 entries
    put32(&bytes, 0x44, 2 | 0x100)
    put32(&bytes, 0x48, 2 | 0x8400)
    let bar = PciBarExtent(index: 2, bytes: 0x9000)!
    switch inventory(bytes, bars: [bar]) {
    case .success(let inventory):
      XCTAssertNil(inventory.msi)
      guard let msix = inventory.msix else { return XCTFail("missing MSI-X") }
      XCTAssertEqual(msix.offset, 0x40)
      XCTAssertEqual(msix.tableSize, 2048)
      XCTAssertEqual(msix.table, MsiXBarStructure(barIndex: 2, offset: 0x100, bytes: 32768))
      XCTAssertEqual(msix.pendingBits, MsiXBarStructure(barIndex: 2, offset: 0x8400, bytes: 256))
    case .failure(let rejection):
      XCTFail("unexpected rejection \(rejection)")
    }
  }

  func testMsiXRejectsOverlappingStructuresBeforeAnyVectorUse() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x11
    put16(&bytes, 0x42, 1)  // two entries: 32 table bytes, 8 PBA bytes
    put32(&bytes, 0x44, 0 | 0x100)
    put32(&bytes, 0x48, 0 | 0x110)  // overlaps bytes 0x110...0x11f
    let bar = PciBarExtent(index: 0, bytes: 0x1000)!
    switch inventory(bytes, bars: [bar]) {
    case .success: XCTFail("overlapping MSI-X structures were admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .invalidMsiXLocation)
    }
  }

  func testMsiXRejectsReservedOrMissingBarAndShortExtents() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x11
    put16(&bytes, 0x42, 0)
    put32(&bytes, 0x44, 6)  // reserved BIR
    put32(&bytes, 0x48, 0)
    switch inventory(bytes, bars: []) {
    case .success: XCTFail("reserved BIR was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .invalidMsiXLocation)
    }

    put32(&bytes, 0x44, 1 | 0xff8)
    put32(&bytes, 0x48, 1 | 0x1000)
    let bar = PciBarExtent(index: 1, bytes: 0x1000)!
    switch inventory(bytes, bars: [bar]) {
    case .success: XCTFail("short BAR extent was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .invalidMsiXLocation)
    }

    put32(&bytes, 0x44, 1)
    put32(&bytes, 0x48, 1 | 0x40)
    put16(&bytes, 0x42, 0x800)
    switch inventory(bytes, bars: [bar]) {
    case .success: XCTFail("reserved MSI-X control bit was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedMsiXCapability)
    }
  }

  func testMsiInventoryDecodesThirtyTwoVector64BitMaskedLayout() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x05
    bytes[0x41] = 0
    // MMC exponent five (32 vectors), 64-bit address, per-vector masking.
    put16(&bytes, 0x42, (5 << 1) | 0x80 | 0x100)
    switch inventory(bytes) {
    case .success(let inventory):
      guard let msi = inventory.msi else { return XCTFail("missing MSI") }
      XCTAssertEqual(msi.capableVectorCount, 32)
      XCTAssertTrue(msi.uses64BitAddress)
      XCTAssertTrue(msi.perVectorMasking)
      XCTAssertEqual(msi.maskOffset, 0x50)
      XCTAssertEqual(msi.pendingOffset, 0x54)
      XCTAssertTrue(msi.supportsExactAllocation(count: 32))
      XCTAssertTrue(msi.supportsExactAllocation(count: 16))
      XCTAssertFalse(msi.supportsExactAllocation(count: 3))
      XCTAssertFalse(msi.supportsExactAllocation(count: 64))
      XCTAssertNil(inventory.msix)
    case .failure(let rejection):
      XCTFail("unexpected rejection \(rejection)")
    }
  }

  func testMsiRejectsReservedExponentAndTruncatedMaskedLayout() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x05
    put16(&bytes, 0x42, 6 << 1)
    switch inventory(bytes) {
    case .success: XCTFail("reserved MSI exponent was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedMsiCapability)
    }

    put16(&bytes, 0x42, 0x200)
    switch inventory(bytes) {
    case .success: XCTFail("reserved MSI control bit was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedMsiCapability)
    }

    bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0xf8
    bytes[0xf8] = 0x05
    put16(&bytes, 0xfa, 0x100)  // masking layout would cross 0x100
    switch inventory(bytes) {
    case .success: XCTFail("truncated MSI capability was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedMsiCapability)
    }
  }

  func testCapabilityListRejectsCyclesDuplicatesBadPointersAndDepth() {
    var bytes = [UInt8](repeating: 0, count: 256)
    put16(&bytes, 0x06, 0x10)
    bytes[0x34] = 0x40
    bytes[0x40] = 0x01
    bytes[0x41] = 0x40
    switch inventory(bytes) {
    case .success: XCTFail("cyclic capability list was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .capabilityListCycle)
    }

    bytes[0x41] = 0x44
    bytes[0x44] = 0x05
    bytes[0x45] = 0x48
    bytes[0x48] = 0x05
    bytes[0x49] = 0
    put16(&bytes, 0x46, 0)
    put16(&bytes, 0x4a, 0)
    switch inventory(bytes) {
    case .success: XCTFail("duplicate MSI capabilities were admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .duplicateMsiCapability)
    }

    bytes[0x34] = 2
    switch inventory(bytes) {
    case .success: XCTFail("misaligned low capability pointer was admitted")
    case .failure(let rejection): XCTAssertEqual(rejection, .malformedCapabilityList)
    }
  }

  func testMsiXAllocatorPublishesExactAtomicSparseBatches() {
    var allocator = MsiXVectorAllocator(tableSize: 8)!
    XCTAssertEqual(allocator.allocate(count: 3), [0, 1, 2])
    XCTAssertEqual(allocator.freeCount, 5)
    XCTAssertNil(allocator.allocate(count: 6))
    XCTAssertEqual(allocator.freeCount, 5, "failed allocation changed indices")

    XCTAssertFalse(allocator.retire([1, 9]))
    XCTAssertTrue(allocator.isAllocated(1), "failed retirement changed indices")
    XCTAssertTrue(allocator.retire([1, 2]))
    XCTAssertFalse(allocator.isAllocated(1))
    XCTAssertFalse(allocator.isAllocated(2))
    XCTAssertTrue(allocator.isAllocated(0))

    XCTAssertEqual(allocator.allocate(count: 2), [1, 2])
    XCTAssertEqual(allocator.allocate(count: 5), [3, 4, 5, 6, 7])
    XCTAssertNil(allocator.allocate(count: 1))
  }

  func testMsiXAllocatorRejectsMalformedRetirementWithoutPartialReuse() {
    var allocator = MsiXVectorAllocator(tableSize: 4)!
    XCTAssertEqual(allocator.allocate(count: 3), [0, 1, 2])
    XCTAssertFalse(allocator.retire([]))
    XCTAssertFalse(allocator.retire([0, 0]))
    XCTAssertFalse(allocator.retire([0, 3]))
    XCTAssertTrue(allocator.isAllocated(0))
    XCTAssertTrue(allocator.isAllocated(1))
    XCTAssertTrue(allocator.isAllocated(2))
    XCTAssertTrue(allocator.retire([2, 0]))
    XCTAssertEqual(allocator.allocate(count: 2), [0, 2])
  }
}
