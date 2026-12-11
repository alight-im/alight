import TarwinDebugImage
import XCTest

@testable import TarwinPanicRecord

/// Pinned extent storage with the lifetime the inventory API requires.
final class DumpInventoryFixture {
  typealias Entry = (base: UInt64, length: UInt64, type: UInt32, attributes: UInt32)
  let storage: UnsafeMutableBufferPointer<DumpExtent>
  let backing: UnsafeMutableRawBufferPointer
  let inventory: KernelDumpMemoryInventory?

  init(entries: [Entry], directBytes: UInt64 = 0x1_0000, storageEntries: Int? = nil) {
    storage = UnsafeMutableBufferPointer<DumpExtent>.allocate(
      capacity: storageEntries ?? max(2, entries.count * 2))
    backing = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(directBytes), alignment: 4096)
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    let virtual = UInt64(UInt(bitPattern: backing.baseAddress!))
    inventory = KernelDumpMemoryInventory(
      entryCount: UInt64(entries.count),
      entry: { index in
        index < UInt64(entries.count) ? entries[Int(index)] : nil
      },
      storage: storage,
      directMapPhysicalBase: 0,
      directMapPhysicalBytes: directBytes,
      directMapVirtualBase: virtual)
  }

  deinit {
    backing.deallocate()
    storage.deallocate()
  }

  var virtualBase: UInt64 { UInt64(UInt(bitPattern: backing.baseAddress!)) }
}

/// A polled block device whose medium is host memory. It implements the real
/// writer's contract rather than imitating one of its hardware drivers.
final class MemoryDumpDevice: PolledBlockDevice {
  let blockBytes: UInt64 = 512
  let blockCount: UInt64
  let transfer: UnsafeMutableRawBufferPointer
  let medium: UnsafeMutableRawBufferPointer
  private(set) var writes = 0
  private(set) var flushes = 0

  init(blocks: UInt64 = 64) {
    blockCount = blocks
    transfer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 4096)
    medium = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(blocks) * 512, alignment: 4096)
    medium.initializeMemory(as: UInt8.self, repeating: 0)
  }
  deinit {
    transfer.deallocate()
    medium.deallocate()
  }

  func write(block: UInt64, blocks: UInt64) -> Bool {
    guard block <= blockCount, blocks <= blockCount - block,
      UInt64(transfer.count) >= blocks * blockBytes
    else { return false }
    // Invariant: both buffers are fixture-owned, non-overlapping and large
    // enough as checked above; the device model copies exactly the transfer.
    unsafe medium.baseAddress!.advanced(by: Int(block * blockBytes)).copyMemory(
      from: transfer.baseAddress!, byteCount: Int(blocks * blockBytes))
    writes += 1
    return true
  }
  func flush() -> Bool {
    flushes += 1
    return true
  }
}

final class KernelMemoryDumpTests: XCTestCase {
  func testAnUnsortedMixedMapBecomesSortedFilteredCoalescedExtents() throws {
    let fixture = DumpInventoryFixture(entries: [
      (0x3000, 0x1000, 0, 0),  // usable
      (0x2000, 0x1000, 1, 0),  // reserved
      (0x4000, 0x1000, 9, 0),  // panic record
      (0x1000, 0x1000, 8, 0),  // boot information
      (0x8000, 0x1000, 5, 0),  // ACPI NVS
    ])
    let inventory = try XCTUnwrap(fixture.inventory)
    XCTAssertEqual(inventory.extentCount, 2)
    XCTAssertEqual(inventory.extent(0), DumpExtent(base: 0x1000, bytes: 0x1000))
    XCTAssertEqual(inventory.extent(1), DumpExtent(base: 0x3000, bytes: 0x2000))
    XCTAssertEqual(inventory.extent(2), nil)
  }

  func testOverlapsEmptyWrappingAndTopOverflowingMapsAreNoInventory() {
    let overlap = DumpInventoryFixture(entries: [
      (0x1000, 0x2000, 1, 0), (0x1800, 0x1000, 0, 0),
    ])
    XCTAssertNil(overlap.inventory)
    let empty = DumpInventoryFixture(entries: [(0x1000, 0, 0, 0)])
    XCTAssertNil(empty.inventory)
    let wrapping = DumpInventoryFixture(entries: [(UInt64.max - 3, 8, 0, 0)])
    XCTAssertNil(wrapping.inventory)
    // Even the last byte cannot be represented as an exclusive-end extent;
    // the inventory must reject it rather than overflow its ordering proof.
    let top = DumpInventoryFixture(entries: [(UInt64.max, 1, 0, 0)])
    XCTAssertNil(top.inventory)
    let noEvidence = DumpInventoryFixture(entries: [
      (0x1000, 0x1000, 1, 0), (0x2000, 0x1000, 5, 0),
    ])
    XCTAssertNil(noEvidence.inventory)
  }

  func testExactFitStorageIsRequiredForTheParallelSortMetadata() {
    let entries: [DumpInventoryFixture.Entry] = [(0x1000, 0x1000, 0, 0)]
    XCTAssertNil(DumpInventoryFixture(entries: entries, storageEntries: 1).inventory)
    XCTAssertNotNil(DumpInventoryFixture(entries: entries, storageEntries: 2).inventory)
  }

  func testAnExtentOutsideTheDirectMapIsUnreadableBeforeAnyWrite() throws {
    let fixture = DumpInventoryFixture(entries: [(0x9000, 0x1000, 0, 0)], directBytes: 0x8000)
    let inventory = try XCTUnwrap(fixture.inventory)
    XCTAssertNil(inventory.map(DumpExtent(base: 0x9000, bytes: 0x1000)))
    var device = MemoryDumpDevice()
    let result = writePanicKernelMemoryDump(
      debugImage: true,
      device: &device,
      context: DumpContext(
        architecture: .aarch64, imageBase: 0, directMapBase: 0, translationRoot: 0, monotonic: 0),
      inventory: inventory)
    XCTAssertEqual(result, .unreadable)
    XCTAssertEqual(device.writes, 0)
  }

  /// The boot-time composition subtracts writer-owned memory before the
  /// panic writer starts. The payload therefore jumps directly over the
  /// reserved transfer/context range rather than copying bytes the writer is
  /// mutating, while the committed image still validates whole.
  func testBootMemoryPlanSubtractsWriterReservationsBeforeWriting() throws {
    let entries: [DumpInventoryFixture.Entry] = [(0x1000, 0x1000, 0, 0)]
    let reservations = [DumpExtent(base: 0x1400, bytes: 0x400)]
    let inventoryStorage = UnsafeMutableBufferPointer<DumpExtent>.allocate(capacity: 2)
    let planStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x2000, alignment: 4096)
    defer {
      backing.deallocate()
      planStorage.deallocate()
      inventoryStorage.deallocate()
    }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    for index in 0..<0x1000 {
      backing[0x1000 + index] = UInt8((index * 37 + (index >> 3)) & 0xff)
    }
    let virtual = UInt64(UInt(bitPattern: backing.baseAddress!))
    guard let plan = KernelDumpBootMemoryPlan(
      entryCount: UInt64(entries.count),
      entry: { index in index < UInt64(entries.count) ? entries[Int(index)] : nil },
      reservationCount: UInt64(reservations.count),
      reservation: { index in index < UInt64(reservations.count) ? reservations[Int(index)] : nil },
      inventoryStorage: inventoryStorage,
      planStorage: planStorage,
      directMapPhysicalBase: 0,
      directMapPhysicalBytes: 0x2000,
      directMapVirtualBase: virtual)
    else {
      XCTFail("valid writer-reservation evidence refused a boot memory plan")
      return
    }
    XCTAssertEqual(plan.extentCount, 2)
    XCTAssertEqual(plan.extent(0), DumpExtent(base: 0x1000, bytes: 0x400))
    XCTAssertEqual(plan.extent(1), DumpExtent(base: 0x1800, bytes: 0x800))

    var device = MemoryDumpDevice()
    let result = writePanicKernelMemoryDump(
      debugImage: true,
      device: &device,
      context: DumpContext(
        architecture: .aarch64, imageBase: 0, directMapBase: 0, translationRoot: 0, monotonic: 0),
      memoryPlan: plan)
    XCTAssertEqual(result, .written)
    let evidence = try XCTUnwrap(validateKernelDumpEvidence(
      capacity: UInt64(device.medium.count),
      byte: { index in device.medium[Int(index)] }))
    XCTAssertEqual(evidence.header.extentCount, 2)
    XCTAssertEqual(evidence.header.payloadBytes, 0xc00)
    let payload = Int(evidence.header.payloadBlock * evidence.header.blockBytes)
    XCTAssertEqual(device.medium[payload], backing[0x1000])
    XCTAssertEqual(device.medium[payload + 0x400], backing[0x1800])
    XCTAssertNotEqual(device.medium[payload + 0x400], backing[0x1400])
  }

  /// Reservation subtraction is conservative at the composition boundary:
  /// a writer reservation outside kernel memory evidence cannot be proved to
  /// exclude mutation of the copied image, so there is no panic-time plan.
  func testWriterReservationOutsideKernelMemoryIsNoBootMemoryPlan() {
    let entries: [DumpInventoryFixture.Entry] = [(0x1000, 0x1000, 0, 0)]
    let reservations = [DumpExtent(base: 0x4000, bytes: 0x1000)]
    let inventoryStorage = UnsafeMutableBufferPointer<DumpExtent>.allocate(capacity: 2)
    let planStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 16)
    defer {
      planStorage.deallocate()
      inventoryStorage.deallocate()
    }
    if KernelDumpBootMemoryPlan(
      entryCount: UInt64(entries.count),
      entry: { index in index < UInt64(entries.count) ? entries[Int(index)] : nil },
      reservationCount: UInt64(reservations.count),
      reservation: { index in index < UInt64(reservations.count) ? reservations[Int(index)] : nil },
      inventoryStorage: inventoryStorage,
      planStorage: planStorage,
      directMapPhysicalBase: 0,
      directMapPhysicalBytes: 0x2000,
      directMapVirtualBase: 0x1000) != nil
    {
      XCTFail("a writer reservation outside kernel memory became a boot memory plan")
    }
  }

  func testTheInventoryWritesACommittedDumpThroughTheRealWriter() throws {
    let fixture = DumpInventoryFixture(entries: [(0x1000, 0x200, 0, 0)])
    for index in 0..<0x200 { fixture.backing[0x1000 + index] = UInt8(index & 0xff) }
    let inventory = try XCTUnwrap(fixture.inventory)
    var device = MemoryDumpDevice()
    let result = writePanicKernelMemoryDump(
      debugImage: true,
      device: &device,
      context: DumpContext(
        architecture: .x64, imageBase: 0x2000, directMapBase: 0, translationRoot: 0x3000,
        monotonic: 4),
      inventory: inventory)
    XCTAssertEqual(result, .written)
    XCTAssertGreaterThan(device.writes, 1)
    XCTAssertGreaterThan(device.flushes, 1)
    XCTAssertEqual(device.medium[6], KernelDumpLayout.committed)
    var magic: UInt32 = 0
    for index in 0..<4 { magic |= UInt32(device.medium[index]) << UInt32(index * 8) }
    XCTAssertEqual(magic, KernelDumpLayout.magic)
  }


  func testConstructionCostDoesNotScaleWithSparePinnedStorage() throws {
    let entries: [DumpInventoryFixture.Entry] = [
      (0x5000, 0x1000, 0, 0), (0x1000, 0x1000, 8, 0),
      (0x3000, 0x1000, 1, 0), (0x2000, 0x1000, 9, 0),
    ]
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 0x10000, alignment: 4096)
    let virtual = UInt64(UInt(bitPattern: backing.baseAddress!))

    func build(_ spareMultiplier: Int) -> Duration {
      let storage = UnsafeMutableBufferPointer<DumpExtent>.allocate(
        capacity: entries.count * 2 * spareMultiplier)
      defer { storage.deallocate() }
      var best = Duration.seconds(60)
      for _ in 0..<20 {
        let elapsed = ContinuousClock().measure {
          _ = KernelDumpMemoryInventory(
            entryCount: UInt64(entries.count),
            entry: { entries[Int($0)] },
            storage: storage,
            directMapPhysicalBase: 0,
            directMapPhysicalBytes: 0x10000,
            directMapVirtualBase: virtual)
        }
        best = min(best, elapsed)
      }
      return best
    }

    let exact = build(1)
    let spare = build(65_536)
    backing.deallocate()
    print("dump inventory spare storage: exact \(exact), 65536x spare \(spare)")
    XCTAssertLessThanOrEqual(spare, exact * 8 + .microseconds(20))
  }

  func testInventoryConstructionAtTheDumpFormatExtentLimit() throws {
    let count = Int(KernelDumpLayout.maxExtents)
    var entries: [DumpInventoryFixture.Entry] = []
    entries.reserveCapacity(count)
    for index in 0..<count {
      entries.append((UInt64(index + 1) * 0x1000, 0x800, UInt32(index % 2 == 0 ? 0 : 1), 0))
    }
    let fixture = DumpInventoryFixture(entries: entries, directBytes: UInt64(count + 2) * 0x1000)
    let inventory = try XCTUnwrap(fixture.inventory)
    XCTAssertEqual(inventory.extentCount, UInt64(count / 2))
    XCTAssertEqual(inventory.extent(0), DumpExtent(base: 0x1000, bytes: 0x800))
    XCTAssertEqual(
      inventory.extent(UInt64(count / 2 - 1)),
      DumpExtent(base: UInt64(count - 1) * 0x1000, bytes: 0x800))
  }
}

final class KernelDumpInventoryBenchmark: XCTestCase {
  /// Construction at the dump format's largest extent population. The pinned
  /// scratch is reused across measured iterations exactly as boot-owned
  /// storage may be; input order alternates type and physical ordering.
  func testConstructionBenchmarkAtFormatLimit() {
    let count = Int(KernelDumpLayout.maxExtents)
    var entries: [DumpInventoryFixture.Entry] = []
    entries.reserveCapacity(count)
    for index in stride(from: count - 1, through: 0, by: -1) {
      entries.append((UInt64(index + 1) * 0x1000, 0x800, UInt32(index % 2 == 0 ? 0 : 1), 0))
    }
    let storage = UnsafeMutableBufferPointer<DumpExtent>.allocate(capacity: count * 2)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let virtual = UInt64(UInt(bitPattern: backing.baseAddress!))
    var built = false
    measure {
      built = KernelDumpMemoryInventory(
        entryCount: UInt64(entries.count),
        entry: { entries[Int($0)] },
        storage: storage,
        directMapPhysicalBase: 0,
        directMapPhysicalBytes: 4096,
        directMapVirtualBase: virtual) != nil
    }
    XCTAssertTrue(built)
    backing.deallocate()
    storage.deallocate()
  }
}
