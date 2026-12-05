import TarwinDevice
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

private func messageInventory(msiVectors: UInt16?, msixVectors: UInt16?)
  -> MessageSignaledInterruptInventory
{
  let msi = msiVectors.map {
    MsiCapability(
      offset: 0x40, capableVectorCount: $0, uses64BitAddress: true,
      perVectorMasking: true, maskOffset: 0x50, pendingOffset: 0x54)
  }
  let msix = msixVectors.map {
    MsiXCapability(
      offset: 0x60, tableSize: $0,
      table: MsiXBarStructure(barIndex: 0, offset: 0, bytes: UInt64($0) * 16),
      pendingBits: MsiXBarStructure(
        barIndex: 0, offset: 0x8000, bytes: UInt64((UInt32($0) + 63) / 64) * 8))
  }
  return MessageSignaledInterruptInventory(msi: msi, msix: msix)
}

private func allocateBatch(
  _ allocator: inout PciMessageVectorAllocator, firstOrdinal: UInt32, count: UInt16
) -> (Result<PciMessageInterruptMechanism, PciMessageVectorAllocationRefusal>, [UInt16]) {
  var vectors = [UInt16](repeating: 0xffff, count: Int(count))
  let result = vectors.withUnsafeMutableBufferPointer {
    allocator.allocate(firstOrdinal: firstOrdinal, count: count, into: $0)
  }
  return (result, vectors)
}

private func retireBatch(
  _ allocator: inout PciMessageVectorAllocator, firstOrdinal: UInt32, count: UInt16
) -> (Result<PciMessageInterruptMechanism, PciMessageVectorRetirementRejection>, [UInt16]) {
  var vectors = [UInt16](repeating: 0xffff, count: Int(count))
  let result = vectors.withUnsafeMutableBufferPointer {
    allocator.retire(firstOrdinal: firstOrdinal, count: count, into: $0)
  }
  return (result, vectors)
}

final class MessageSignaledInterruptTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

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

  func testLeaseAllocatorKeepsOrdinalVectorMappingAcrossIndexReuse() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 8))
    let first = allocateBatch(&allocator, firstOrdinal: 0, count: 3)
    XCTAssertEqual(first.0, .success(.msix))
    XCTAssertEqual(first.1, [0, 1, 2])
    XCTAssertEqual(allocator.liveCount, 3)
    XCTAssertEqual(allocator.binding(ordinal: 2), PciMessageVectorBinding(ordinal: 2, vector: 2, mechanism: .msix))

    let retired = retireBatch(&allocator, firstOrdinal: 0, count: 3)
    XCTAssertEqual(retired.0, .success(.msix))
    XCTAssertEqual(retired.1, [0, 1, 2])
    XCTAssertEqual(allocator.liveCount, 0)
    XCTAssertNil(allocator.activeMechanism)
    XCTAssertNil(allocator.binding(ordinal: 0))

    // Kernel ordinals are not reused after a failed publication even though
    // the hardware table indices underneath them are. The map, not ordinal
    // arithmetic, is what makes the later binding exact.
    let later = allocateBatch(&allocator, firstOrdinal: 3, count: 2)
    XCTAssertEqual(later.0, .success(.msix))
    XCTAssertEqual(later.1, [0, 1])
    XCTAssertEqual(allocator.binding(ordinal: 3), PciMessageVectorBinding(ordinal: 3, vector: 0, mechanism: .msix))
    XCTAssertEqual(allocator.binding(ordinal: 4), PciMessageVectorBinding(ordinal: 4, vector: 1, mechanism: .msix))
    XCTAssertNil(allocator.binding(ordinal: 2))
  }

  func testLeaseAllocatorRefusesOrdinalConflictWithoutChangingState() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 8))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 0, count: 2).0, .success(.msix))
    let before = allocator
    let conflict = allocateBatch(&allocator, firstOrdinal: 1, count: 2)
    XCTAssertEqual(conflict.0, .failure(.ordinalInUse))
    XCTAssertEqual(allocator, before)
  }

  func testLeaseAllocatorNeverMixesMsiIntoALiveMsiXLease() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: 4, msixVectors: 4))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 0, count: 2).0, .success(.msix))
    // MSI could represent four vectors, but the live MSI-X allocation locks
    // the function's mechanism; fallback exists only before the first vector.
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 2, count: 4).0, .failure(.exhausted))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 2, count: 2).0, .success(.msix))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 4, count: 1).0, .failure(.exhausted))
  }

  func testLeaseAllocatorFallsBackToMsiOnlyBeforeTheFirstLiveVector() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: 4, msixVectors: 2))
    let msi = allocateBatch(&allocator, firstOrdinal: 0, count: 4)
    XCTAssertEqual(msi.0, .success(.msi))
    XCTAssertEqual(msi.1, [0, 1, 2, 3])
    XCTAssertEqual(allocator.activeMechanism, .msi)
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 4, count: 1).0, .failure(.exhausted))

    let retired = retireBatch(&allocator, firstOrdinal: 0, count: 4)
    XCTAssertEqual(retired.0, .success(.msi))
    XCTAssertEqual(retired.1, [0, 1, 2, 3])
    XCTAssertNil(allocator.activeMechanism)
    // Once nothing is live the failed MSI attempt is gone completely, so the
    // deterministic preference can select MSI-X for a batch it carries better.
    let msix = allocateBatch(&allocator, firstOrdinal: 4, count: 2)
    XCTAssertEqual(msix.0, .success(.msix))
    XCTAssertEqual(msix.1, [0, 1])
  }

  func testLeaseAllocatorDistinguishesAbsentUnsupportedAndExhaustedGeometry() {
    var empty = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: nil))
    XCTAssertEqual(allocateBatch(&empty, firstOrdinal: 0, count: 1).0, .failure(.noUsableCapability))

    var msiOnly = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: 4, msixVectors: nil))
    XCTAssertEqual(allocateBatch(&msiOnly, firstOrdinal: 0, count: 3).0, .failure(.unsupportedCount))
    XCTAssertEqual(allocateBatch(&msiOnly, firstOrdinal: 0, count: 4).0, .success(.msi))

    var smallTable = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 2))
    XCTAssertEqual(allocateBatch(&smallTable, firstOrdinal: 0, count: 3).0, .failure(.unsupportedCount))
    XCTAssertEqual(allocateBatch(&smallTable, firstOrdinal: 0, count: 2).0, .success(.msix))
    XCTAssertEqual(allocateBatch(&smallTable, firstOrdinal: 2, count: 1).0, .failure(.exhausted))
  }

  func testLeaseAllocatorRetirementValidationIsAtomic() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 4))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 0, count: 2).0, .success(.msix))
    let before = allocator
    XCTAssertEqual(retireBatch(&allocator, firstOrdinal: 1, count: 2).0, .failure(.unknownOrdinal))
    XCTAssertEqual(allocator, before)

    var shortOutput = [UInt16](repeating: 0, count: 1)
    let mismatch = shortOutput.withUnsafeMutableBufferPointer {
      allocator.retire(firstOrdinal: 0, count: 2, into: $0)
    }
    XCTAssertEqual(mismatch, .failure(.outputMismatch))
    XCTAssertEqual(allocator, before)

    let retired = retireBatch(&allocator, firstOrdinal: 0, count: 2)
    XCTAssertEqual(retired.0, .success(.msix))
    XCTAssertEqual(allocator.liveCount, 0)
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 2, count: 2).1, [0, 1])
  }

  func testLeaseAllocatorDoesNotMergeAdjacentBatchesInRetirement() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 4))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 0, count: 2).0, .success(.msix))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 2, count: 2).0, .success(.msix))
    let before = allocator
    XCTAssertEqual(
      retireBatch(&allocator, firstOrdinal: 0, count: 4).0,
      .failure(.inconsistentVectorOwnership))
    XCTAssertEqual(allocator, before)
    XCTAssertEqual(retireBatch(&allocator, firstOrdinal: 2, count: 2).0, .success(.msix))
    XCTAssertEqual(allocator.liveCount, 2)
    XCTAssertNotNil(allocator.binding(ordinal: 0))
    XCTAssertNil(allocator.binding(ordinal: 2))
  }

  func testLeaseAllocatorPackedMapCoversTheWholeArchitecturalOrdinalSpace() {
    var allocator = PciMessageVectorAllocator(
      inventory: messageInventory(msiVectors: nil, msixVectors: 2048))
    let whole = allocateBatch(&allocator, firstOrdinal: 0, count: 2048)
    XCTAssertEqual(whole.0, .success(.msix))
    XCTAssertEqual(allocator.liveCount, 2048)
    XCTAssertEqual(
      allocator.binding(ordinal: 2047),
      PciMessageVectorBinding(ordinal: 2047, vector: 2047, mechanism: .msix))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 0, count: 1).0, .failure(.ordinalInUse))
    XCTAssertEqual(allocateBatch(&allocator, firstOrdinal: 2047, count: 2).0, .failure(.invalidOrdinalRange))
  }

  /// Binding lookup is on every activation and completion path. It must stay
  /// flat when a function reaches the architectural vector limit rather than
  /// scanning live ordinals or MSI-X table entries.
  func testLeaseAllocatorBindingBenchmarkAtArchitecturalScale() {
    func populated(_ batches: Int) -> PciMessageVectorAllocator {
      var allocator = PciMessageVectorAllocator(
        inventory: messageInventory(msiVectors: nil, msixVectors: 2048))
      for batch in 0..<batches {
        XCTAssertEqual(
          allocateBatch(&allocator, firstOrdinal: UInt32(batch * 64), count: 64).0,
          .success(.msix))
      }
      return allocator
    }
    func measure(
      _ allocator: PciMessageVectorAllocator, ordinal: UInt32, iterations: Int
    ) -> UInt64 {
      var hits = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if allocator.binding(ordinal: ordinal) != nil { hits += 1 }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(hits, iterations)
      return end - start
    }

    let iterations = 4_096
    let small = measure(populated(1), ordinal: 63, iterations: iterations)
    let large = measure(populated(32), ordinal: 2047, iterations: iterations)
    print("message vector binding benchmark: \(small) ns at 64 live, \(large) ns at 2048 live")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "ordinal binding lookup grew toward a scan of the live vector population")
  }
}
