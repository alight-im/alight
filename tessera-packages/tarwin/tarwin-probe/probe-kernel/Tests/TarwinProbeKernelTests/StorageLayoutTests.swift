import TarwinProbe
import TarwinProbeKernel
import XCTest

final class ProbeKernelStorageLayoutTests: XCTestCase {
  func testLayoutIsAlignedOrderedAndExactlySized() throws {
    let layout = try XCTUnwrap(
      ProbeKernelStorageLayout(probeSlots: 3, imageSlotBytes: 8192, hookPointCapacity: 11))
    XCTAssertEqual(layout.probeSlots, 3)
    XCTAssertEqual(layout.imageSlotBytes, 8192)
    XCTAssertEqual(layout.hookPointCapacity, 11)
    XCTAssertEqual(layout.totalBytes % 4096, 0)
    XCTAssertEqual(layout.imagesOffset % 4096, 0)
    XCTAssertEqual(layout.cellsOffset % 8, 0)
    XCTAssertLessThanOrEqual(layout.recordsOffset, layout.headersOffset)
    XCTAssertLessThanOrEqual(layout.headersOffset, layout.loadedOffset)
    XCTAssertLessThanOrEqual(layout.loadedOffset, layout.bindingsOffset)
    XCTAssertLessThanOrEqual(layout.bindingsOffset, layout.locksOffset)
    XCTAssertLessThanOrEqual(layout.locksOffset, layout.cellsOffset)
    XCTAssertLessThanOrEqual(layout.cellsOffset, layout.imagesOffset)
    XCTAssertLessThanOrEqual(layout.imagesOffset + 3 * 8192, layout.hookPointsOffset)
    XCTAssertLessThanOrEqual(layout.hookPointsOffset, layout.totalBytes)
  }

  func testInvalidCapacitiesAndImageSlotsAreRefused() {
    XCTAssertNil(ProbeKernelStorageLayout(probeSlots: 0, imageSlotBytes: 8192, hookPointCapacity: 1))
    XCTAssertNil(ProbeKernelStorageLayout(probeSlots: 1, imageSlotBytes: 8192, hookPointCapacity: 0))
    XCTAssertNil(ProbeKernelStorageLayout(probeSlots: 1, imageSlotBytes: 4096, hookPointCapacity: 1))
    XCTAssertNil(ProbeKernelStorageLayout(probeSlots: 1, imageSlotBytes: 8192 + 1, hookPointCapacity: 1))
  }

  func testLayoutScalesToKernelPoolCapacities() throws {
    let layout = try XCTUnwrap(
      ProbeKernelStorageLayout(probeSlots: 256, imageSlotBytes: 16384, hookPointCapacity: 1024))
    XCTAssertEqual(layout.imagesOffset % 4096, 0)
    XCTAssertEqual(layout.totalBytes % 4096, 0)
    XCTAssertGreaterThan(layout.totalBytes, 256 * 16384)
    XCTAssertLessThan(layout.totalBytes, 256 * 16384 + (1 << 22))
  }

  func testInstallsHookDirectoryAndProbeSpaceOverOnePinnedExtent() throws {
    let layout = try XCTUnwrap(
      ProbeKernelStorageLayout(probeSlots: 2, imageSlotBytes: 8192, hookPointCapacity: 4))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: layout.totalBytes, alignment: 4096)
    defer { storage.deallocate() }
    let directoryObject = UnsafeMutablePointer<ProbeHookDirectory>.allocate(capacity: 1)
    let spaceObject = UnsafeMutablePointer<KernelProbeSpace>.allocate(capacity: 1)
    defer {
      directoryObject.deallocate()
      spaceObject.deallocate()
    }
    let host = Host(probes: 1, points: 1)
    XCTAssertTrue(
      layout.install(
        storage: storage, hookDirectoryAt: directoryObject, probeSpaceAt: spaceObject,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))
    defer {
      directoryObject.deinitialize(count: 1)
      spaceObject.deinitialize(count: 1)
    }

    XCTAssertEqual(directoryObject.pointee.register(.tracepoint), 1)
    XCTAssertEqual(directoryObject.pointee.register(.packet), 2)
    XCTAssertEqual(directoryObject.pointee.register(.entry), 3)
    XCTAssertEqual(directoryObject.pointee.register(.exit), 4)
    XCTAssertNil(directoryObject.pointee.register(.scheduler))
    XCTAssertEqual(spaceObject.pointee.probeCount, 0)
    XCTAssertEqual(spaceObject.pointee.imageSlotBytes, 8192)
    let images = try XCTUnwrap(layout.images(in: storage))
    XCTAssertTrue(KernelProbeSpace.validImageStorage(images, probeSlots: 2))
  }

  func testInstallRefusesMisalignedOrShortStorage() throws {
    let layout = try XCTUnwrap(
      ProbeKernelStorageLayout(probeSlots: 1, imageSlotBytes: 8192, hookPointCapacity: 1))
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: layout.totalBytes + 4096, alignment: 4096)
    defer { storage.deallocate() }
    let directoryObject = UnsafeMutablePointer<ProbeHookDirectory>.allocate(capacity: 1)
    let spaceObject = UnsafeMutablePointer<KernelProbeSpace>.allocate(capacity: 1)
    defer {
      directoryObject.deallocate()
      spaceObject.deallocate()
    }
    let host = Host(probes: 1, points: 1)
    let short = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress, count: layout.totalBytes - 1)
    XCTAssertFalse(
      layout.install(
        storage: short, hookDirectoryAt: directoryObject, probeSpaceAt: spaceObject,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))
    let misaligned = UnsafeMutableRawBufferPointer(
      start: storage.baseAddress?.advanced(by: 8), count: layout.totalBytes)
    XCTAssertFalse(
      layout.install(
        storage: misaligned, hookDirectoryAt: directoryObject, probeSpaceAt: spaceObject,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))

    let overlappingDirectory = storage.baseAddress!.advanced(by: layout.imagesOffset)
      .assumingMemoryBound(to: ProbeHookDirectory.self)
    XCTAssertFalse(
      layout.install(
        storage: storage, hookDirectoryAt: overlappingDirectory, probeSpaceAt: spaceObject,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))
    let overlappingSpace = storage.baseAddress!.advanced(by: layout.imagesOffset)
      .assumingMemoryBound(to: KernelProbeSpace.self)
    XCTAssertFalse(
      layout.install(
        storage: storage, hookDirectoryAt: directoryObject, probeSpaceAt: overlappingSpace,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))

    let sharedObjectStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 64)
    defer { sharedObjectStorage.deallocate() }
    let sameDirectory = sharedObjectStorage.baseAddress!.assumingMemoryBound(
      to: ProbeHookDirectory.self)
    let sameSpace = sharedObjectStorage.baseAddress!.assumingMemoryBound(
      to: KernelProbeSpace.self)
    XCTAssertFalse(
      layout.install(
        storage: storage, hookDirectoryAt: sameDirectory, probeSpaceAt: sameSpace,
        objects: UnsafePointer(host.space), koids: UnsafePointer(host.koids),
        resources: UnsafePointer(host.resources), policy: host.policy))
  }
}
