import XCTest
@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinMM

// TLS initialization copies through caller-pinned scratch while it continues
// to read the image list, thread list, order storage and protection plan.
// Those extents are part of the memory-ownership proof: an overlapping call
// must be refused before the first scratch or order write.

private final class TLSOwnershipMemoryWorld {
  static let page = 16384
  let objects: UnsafeMutablePointer<MemoryObjectSpace>
  private var releases: [() -> Void] = []

  init() throws {
    let records = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 1)
    records.initialize(repeating: MemoryObjectRecord())
    let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 1)
    entries.initialize(repeating: MemoryObjectPage())
    let slots = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 1)
    slots.initialize(repeating: MemoryPageSlot())
    let index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.page, alignment: Self.page)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    objects = UnsafeMutablePointer<MemoryObjectSpace>.allocate(capacity: 1)
    guard
      let made = MemoryObjectSpace(
        objects: records, entries: entries, pages: slots, bytes: bytes, index: index,
        pageCapacity: 1, pageSize: Self.page)
    else { throw CancellationError() }
    objects.initialize(to: made)
    releases.append { [objects] in
      objects.deinitialize(count: 1)
      objects.deallocate()
      records.deallocate()
      entries.deallocate()
      slots.deallocate()
      index.deallocate()
      bytes.deallocate()
    }
  }

  deinit { for release in releases.reversed() { release() } }

  func process() throws -> UnsafePointer<UserAddressSpace> {
    let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 1)
    mappings.initialize(repeating: MappingRecord())
    let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 1)
    reservations.initialize(repeating: ReservationRecord())
    let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: UserAddressSpaceIndex())
    let space = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    guard
      let made = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: index,
        architecture: .aarch64, userBits: 47)
    else { throw CancellationError() }
    space.initialize(to: made)
    releases.append {
      space.deinitialize(count: 1)
      space.deallocate()
      mappings.deallocate()
      reservations.deallocate()
      index.deallocate()
    }
    return UnsafePointer(space)
  }
}

private struct TLSOwnershipWriter: LateTLSUserWriter {
  mutating func writeUser(address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool { false }
}

private func tlsOwnershipReservation() throws -> (ImageTLSReservation, StaticTLSLayout) {
  // The shared linkage fixture already has the notes and section inventory
  // `inspectELF` requires. Add a fifth program header naming the first eight
  // RW bytes as this image's PT_TLS template.
  let fixture = LinkFixtureImage(records: LinkRecords()) { file in
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(5, 56, 2)
    let at = 64 + 4 * 56
    put(7, at, 4)
    put(4, at + 4, 4)
    put(UInt64(LinkFixtureImage.rwAt), at + 8, 8)
    put(LinkFixtureImage.base + UInt64(LinkFixtureImage.rwAt), at + 16, 8)
    put(8, at + 32, 8)
    put(8, at + 40, 8)
    put(8, at + 48, 8)
  }
  return try fixture.bytes.withUnsafeBytes { bytes in
    let image = try XCTUnwrap(
      inspectELF(
        bytes, target: ElfMachine.x64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: false))
    var layout = try XCTUnwrap(
      StaticTLSLayout(machine: ElfMachine.x64, threadPointerAlignment: 64))
    let reservation = try XCTUnwrap(reserveInitialImageTLS(image, file: bytes, layout: &layout))
    XCTAssertTrue(layout.reserveSurplus())
    return (reservation, layout)
  }
}

private func tlsOwnershipImage(
  reservation: ImageTLSReservation,
  data: UnsafePointer<ImageProcessData>,
  protections: UnsafeBufferPointer<UInt8>
) -> ProcessTLSImage {
  ProcessTLSImage(reservation: reservation, data: data, protections: protections)
}

final class TLSMemoryOwnershipTests: XCTestCase {
  private enum LateOverlap {
    case orderOverThreads
    case scratchOverThreads
    case scratchOverOrder
  }

  private func lateTLSOverlapResult(_ overlap: LateOverlap) throws
    -> ProcessLateTLSInitialization
  {
    let world = try TLSOwnershipMemoryWorld()
    let (reservation, layout) = try tlsOwnershipReservation()
    let data = UnsafeMutablePointer<ImageProcessData>.allocate(capacity: 1)
    data.initialize(to: ImageProcessData())
    let protectionStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
    protectionStorage.initialize(repeating: 0)
    let threadBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    threadBacking.initializeMemory(as: UInt8.self, repeating: 0)
    let orderBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    orderBacking.initializeMemory(as: UInt8.self, repeating: 0)
    let scratchBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    scratchBacking.initializeMemory(as: UInt8.self, repeating: 0)
    defer {
      scratchBacking.deallocate()
      orderBacking.deallocate()
      threadBacking.deallocate()
      protectionStorage.deallocate()
      data.deinitialize(count: 1)
      data.deallocate()
    }

    let threadBase = threadBacking.baseAddress!.assumingMemoryBound(to: UInt64.self)
    let orderBase = orderBacking.baseAddress!.assumingMemoryBound(to: Int.self)
    let threads = UnsafeBufferPointer(start: threadBase, count: 1)
    let order: UnsafeMutableBufferPointer<Int>
    let scratch: UnsafeMutableRawBufferPointer
    switch overlap {
    case .orderOverThreads:
      order = UnsafeMutableBufferPointer(
        start: threadBacking.baseAddress!.assumingMemoryBound(to: Int.self), count: 1)
      scratch = scratchBacking
    case .scratchOverThreads:
      order = UnsafeMutableBufferPointer(start: orderBase, count: 1)
      scratch = UnsafeMutableRawBufferPointer(start: threadBacking.baseAddress, count: 8)
    case .scratchOverOrder:
      order = UnsafeMutableBufferPointer(start: orderBase, count: 1)
      scratch = UnsafeMutableRawBufferPointer(start: orderBacking.baseAddress, count: 8)
    }

    let image = tlsOwnershipImage(
      reservation: reservation, data: UnsafePointer(data),
      protections: UnsafeBufferPointer(protectionStorage))
    var writer = TLSOwnershipWriter()
    return ProcessLateTLS.initialize(
      layout: layout, image: image, threadPointers: threads,
      objects: UnsafePointer(world.objects), scratch: scratch, orderScratch: order,
      writer: &writer)
  }

  func testLateTLSRefusesOrderScratchOverlappingTheThreadList() throws {
    XCTAssertEqual(try lateTLSOverlapResult(.orderOverThreads), .threadsRefused)
  }

  func testLateTLSRefusesCopyScratchOverlappingTheThreadList() throws {
    XCTAssertEqual(try lateTLSOverlapResult(.scratchOverThreads), .threadsRefused)
  }

  func testLateTLSRefusesCopyScratchOverlappingOrderStorage() throws {
    XCTAssertEqual(try lateTLSOverlapResult(.scratchOverOrder), .threadsRefused)
  }

  func testMainThreadAreaRefusesScratchOverlappingTheImageList() throws {
    let world = try TLSOwnershipMemoryWorld()
    let space = try world.process()
    let (reservation, layout) = try tlsOwnershipReservation()
    let data = UnsafeMutablePointer<ImageProcessData>.allocate(capacity: 1)
    data.initialize(to: ImageProcessData())
    let protectionStorage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
    protectionStorage.initialize(repeating: 0)
    let image = tlsOwnershipImage(
      reservation: reservation, data: UnsafePointer(data),
      protections: UnsafeBufferPointer(protectionStorage))
    let imageStorage = UnsafeMutableBufferPointer<ProcessTLSImage>.allocate(capacity: 1)
    imageStorage.initialize(repeating: image)
    let area = UnsafeMutablePointer<ProcessThreadArea>.allocate(capacity: 1)
    area.initialize(to: ProcessThreadArea())
    defer {
      area.deinitialize(count: 1)
      area.deallocate()
      imageStorage.deallocate()
      protectionStorage.deallocate()
      data.deinitialize(count: 1)
      data.deallocate()
    }

    let scratch = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(mutating: imageStorage.baseAddress), count: 8)
    let result = ProcessMainThreadArea.make(
      layout: layout, images: UnsafeBufferPointer(imageStorage), space: space, base: 1 << 30,
      objects: UnsafePointer(world.objects), area: area, scratch: scratch)
    XCTAssertEqual(result, .layoutRefused)
  }
}
