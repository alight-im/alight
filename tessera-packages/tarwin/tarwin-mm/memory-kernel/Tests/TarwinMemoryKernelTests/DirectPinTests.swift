import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import XCTest

/// Device-access pinning at the memory-space boundary: the pin owns copy-on-
/// write separation and translation withdrawal, the frame lookup is the exact
/// resident-frame snapshot a device programs from, and release is atomic and
/// exactly once before backing returns to reclamation.
final class DirectPinTests: XCTestCase {
  private func create(
    _ host: Host, pages: Int, discardable: Bool = false
  ) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: pages, discardable: discardable) ?? nil
  }

  private func destroy(_ host: Host, _ object: MemoryObjectHandle) -> Bool? {
    KernelMemorySpace<HostLock>.destroyObject(UnsafePointer(host.memory), object: object)
  }

  private func write(
    _ host: Host, _ object: MemoryObjectHandle, bytes: [UInt8], offset: Int = 0
  ) -> Bool? {
    bytes.withUnsafeBytes { input in
      KernelMemorySpace<HostLock>.writeObject(
        UnsafePointer(host.memory), object: object, offset: offset, from: input,
        machine: host.machine())
    }
  }

  private func pin(
    _ host: Host, _ object: MemoryObjectHandle, _ pages: Range<Int>
  ) -> Bool {
    host.memory.pointee.pinObject(
      object, pageRange: pages, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  private func reclaimOnce(_ host: Host) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// A demand-zero hole has no publishable frame. Materialization supplies
  /// one serialized frame answer, pinning keeps that exact answer stable, and
  /// destroying the object makes the handle stale rather than recycling it
  /// into a later object's frame.
  func testTranslationFrameSnapshotTracksResidencyAndObjectLifetime() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 0))
    XCTAssertEqual(write(host, object, bytes: [0x5a]), true)

    guard let materialized = host.memory.pointee.objectTranslationFrame(object, page: 0),
      case .frame(let before) = materialized.location
    else { return XCTFail("materialized backing has no frame") }
    XCTAssertTrue(materialized.taggable)
    XCTAssertTrue(pin(host, object, 0..<1))
    guard let pinnedFrame = host.memory.pointee.objectTranslationFrame(object, page: 0),
      case .frame(let pinned) = pinnedFrame.location
    else { return XCTFail("pinned backing has no frame") }
    XCTAssertTrue(pinnedFrame.taggable)
    XCTAssertEqual(pinned, before)
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 1))
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 2))

    XCTAssertEqual(destroy(host, object), true)
    XCTAssertNil(host.memory.pointee.objectTranslationFrame(object, page: 0))
  }

  /// Release is per page and exactly once: an already released page fails
  /// without disturbing its still-pinned neighbor, and malformed ranges fail
  /// without touching either page.
  func testUnpinReleasesExactPagesExactlyOnce() {
    let host = Host()
    guard let object = create(host, pages: 2) else { return XCTFail("object creation refused") }
    XCTAssertEqual(
      write(host, object, bytes: [UInt8](repeating: 0x63, count: Int(Host.pageSize) * 2)), true)
    XCTAssertTrue(pin(host, object, 0..<2))

    XCTAssertFalse(
      host.memory.pointee.unpinObject(
        object, pageRange: Range(uncheckedBounds: (lower: 1, upper: 0))))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<3))
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 1..<2))
    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 1..<2))
    XCTAssertEqual(destroy(host, object), true)
  }

  /// Multi-page release validates every page before changing one count. A
  /// range whose second page was never pinned answers false and leaves the
  /// first page wired, which keeps its volatile object out of purge; the
  /// exact later release returns that same object to reclamation.
  func testUnpinIsAtomicAcrossTheRangeAndReturnsMemoryToReclaim() {
    let host = Host()
    guard let object = create(host, pages: 2, discardable: true)
    else { return XCTFail("discardable object creation refused") }
    let input = [UInt8](repeating: 0x74, count: Int(Host.pageSize) * 2)
    XCTAssertEqual(write(host, object, bytes: input), true)
    XCTAssertTrue(pin(host, object, 0..<1))

    XCTAssertFalse(host.memory.pointee.unpinObject(object, pageRange: 0..<2))
    XCTAssertNotEqual(reclaimOnce(host), .purgeVolatile)
    var reread = [UInt8](repeating: 0, count: input.count)
    let readBack = reread.withUnsafeMutableBytes { output in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: 0, into: output)
    }
    XCTAssertEqual(readBack, true)
    XCTAssertEqual(reread, input)

    XCTAssertTrue(host.memory.pointee.unpinObject(object, pageRange: 0..<1))
    XCTAssertEqual(reclaimOnce(host), .purgeVolatile)
    let zeroes = [UInt8](repeating: 0, count: input.count)
    reread = [UInt8](repeating: 0xaa, count: input.count)
    let afterPurge = reread.withUnsafeMutableBytes { output in
      KernelMemorySpace<HostLock>.readObject(
        UnsafePointer(host.memory), object: object, offset: 0, into: output)
    }
    XCTAssertEqual(afterPurge, true)
    XCTAssertEqual(reread, zeroes)
    XCTAssertEqual(destroy(host, object), true)
  }

  /// File-backed DMA pinning upgrades the shared cache lease because the
  /// device may write. The frame lookup names exactly the lease physical
  /// address the process translation published; releasing the DMA pin does
  /// not release the backing lease early, while destroying the mapping-owned
  /// object does.
  func testSharedFilePinUpgradeLeaseFrameAndReleaseLayering() {
    let base: UInt64 = 0x800_00c0_0000
    let bytes = [UInt8](repeating: 0x42, count: Int(Host.pageSize))
    let pager = TestFilePager(object: 91, bytes: bytes)
    let host = Host(filePager: pager)
    let client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let backing = pager.backing(object: 91)
    else { return XCTFail("file mapping fixture") }
    XCTAssertTrue(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map) == true)
    let readWrite = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapFile(
      UnsafePointer(host.memory), backing: backing, offset: 0, size: Host.pageSize,
      protection: readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: base, in: map, machine: host.machine())
    XCTAssertEqual(placed ?? nil, base)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    guard let mapped = host.memory.pointee.mappedPage(at: base, in: map),
      let leaf = host.translation(client.process, base)
    else { return XCTFail("file backing was not published") }

    XCTAssertTrue(pin(host, mapped.object, mapped.page..<mapped.page + 1))
    XCTAssertEqual(pager.upgrades, 1)
    guard let leaseFrame = host.memory.pointee.objectTranslationFrame(
      mapped.object, page: mapped.page),
      case .lease(let physical) = leaseFrame.location
    else { return XCTFail("pinned file backing has no lease frame") }
    XCTAssertFalse(leaseFrame.taggable)
    XCTAssertEqual(physical, leaf.physical)

    XCTAssertTrue(host.memory.pointee.unpinObject(mapped.object, pageRange: mapped.page..<mapped.page + 1))
    XCTAssertFalse(host.memory.pointee.unpinObject(mapped.object, pageRange: mapped.page..<mapped.page + 1))
    XCTAssertTrue(pager.unpins.isEmpty, "DMA unpin must not release the backing lease early")
    XCTAssertTrue(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()) == true)
    XCTAssertEqual(pager.unpins.count, 1)
    XCTAssertEqual(pager.unpins.first?.dirty, true, "a DMA pin is conservatively dirty")
    XCTAssertEqual(pager.writebacks.count, 1)
    XCTAssertEqual(host.releasedFileBackings, [backing])
  }
}
