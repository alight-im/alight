import TarwinGPUMemory
import XCTest

private let invalidateTestIommu: GpuSharedVirtualInvalidate = { raw, group, pasid, base, size in
  raw.assumingMemoryBound(to: TestIommu.self).pointee.invalidateRange(
    group: group, pasid: pasid, base: base, size: size)
}

/// The fixed adapter dispatch memory revocation uses to keep device
/// translations coincident with the process page tables they share.
final class SharedVirtualInvalidationTests: XCTestCase {
  private struct ServiceMachine: GpuSharedVirtualServiceMachine {
    let gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation
  }

  private func table(capacity: Int) -> GpuSharedVirtualInvalidation {
    let storage = UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>.allocate(
      capacity: capacity)
    return GpuSharedVirtualInvalidation(entries: storage)
  }

  private func hardware(group: UInt64) -> UnsafeMutablePointer<TestIommu> {
    let pointer = UnsafeMutablePointer<TestIommu>.allocate(capacity: 1)
    var hardware = TestIommu()
    hardware.group = group
    pointer.initialize(to: hardware)
    return pointer
  }

  func testRegistrationPublishesTheExactAdapterOnce() {
    let empty = table(capacity: 0)
    let invalidation = table(capacity: 2)
    let first = hardware(group: 9), second = hardware(group: 10), extra = hardware(group: 11)
    XCTAssertFalse(
      empty.register(
        group: 9, context: UnsafeMutableRawPointer(first), invalidate: invalidateTestIommu))
    XCTAssertFalse(empty.invalidate(device: 9, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertTrue(first.pointee.attach(group: 9, pasid: 3, process: 77))
    XCTAssertTrue(second.pointee.attach(group: 10, pasid: 4, process: 77))

    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertTrue(
      invalidation.register(
        group: 9, context: UnsafeMutableRawPointer(first), invalidate: invalidateTestIommu))
    XCTAssertFalse(
      invalidation.register(
        group: 9, context: UnsafeMutableRawPointer(first), invalidate: invalidateTestIommu),
      "a group registered twice")
    XCTAssertTrue(
      invalidation.register(
        group: 10, context: UnsafeMutableRawPointer(second), invalidate: invalidateTestIommu))
    XCTAssertFalse(
      invalidation.register(
        group: 11, context: UnsafeMutableRawPointer(extra), invalidate: invalidateTestIommu),
      "fixed storage was full")
    XCTAssertFalse(
      invalidation.register(
        group: 0, context: UnsafeMutableRawPointer(extra), invalidate: invalidateTestIommu),
      "group zero is not a binding")

    XCTAssertTrue(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertEqual(first.pointee.invalidated.map { [$0.base, $0.size] }, [[sharedBase, 4096]])
    XCTAssertTrue(second.pointee.invalidated.isEmpty)
    XCTAssertTrue(invalidation.invalidate(device: 10, pasid: 4, base: sharedBase + 4096, size: 8192))
    XCTAssertEqual(
      second.pointee.invalidated.map { [$0.base, $0.size] }, [[sharedBase + 4096, 8192]])
    XCTAssertFalse(invalidation.invalidate(device: 11, pasid: 4, base: sharedBase, size: 4096))
  }

  func testMalformedRangesAndAdapterFailureNeverBecomePartialSuccess() {
    let invalidation = table(capacity: 1)
    let adapter = hardware(group: 9)
    XCTAssertTrue(adapter.pointee.attach(group: 9, pasid: 3, process: 77))
    XCTAssertTrue(
      invalidation.register(
        group: 9, context: UnsafeMutableRawPointer(adapter), invalidate: invalidateTestIommu))

    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 0))
    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase + 1, size: 4096))
    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 2048))
    XCTAssertFalse(
      invalidation.invalidate(
        device: 9, pasid: 3, base: UInt64.max - 4095, size: 8192))
    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 0, base: sharedBase, size: 4096))
    XCTAssertFalse(invalidation.invalidate(device: 0, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertTrue(adapter.pointee.invalidated.isEmpty)

    adapter.pointee.refuseInvalidate = true
    XCTAssertFalse(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertTrue(adapter.pointee.invalidated.isEmpty)
    adapter.pointee.refuseInvalidate = false
    XCTAssertTrue(invalidation.invalidate(device: 9, pasid: 3, base: sharedBase, size: 4096))
    XCTAssertEqual(adapter.pointee.invalidated.map { [$0.base, $0.size] }, [[sharedBase, 4096]])
  }

  func testTheServiceWitnessFeedsMemoryRevocationEnumeration() {
    let host = SharedHost(bindings: 4)
    let invalidation = table(capacity: 2)
    let first = hardware(group: 9), second = hardware(group: 10)
    XCTAssertTrue(first.pointee.attach(group: 9, pasid: 1, process: 77))
    XCTAssertTrue(second.pointee.attach(group: 10, pasid: 2, process: 77))
    XCTAssertTrue(
      invalidation.register(
        group: 9, context: UnsafeMutableRawPointer(first), invalidate: invalidateTestIommu))
    XCTAssertTrue(
      invalidation.register(
        group: 10, context: UnsafeMutableRawPointer(second), invalidate: invalidateTestIommu))
    XCTAssertNotNil(host.table.pointee.bind(device: 9, pasid: 1, process: 77))
    XCTAssertNotNil(host.table.pointee.bind(device: 10, pasid: 2, process: 77))

    let machine = ServiceMachine(gpuSharedVirtualInvalidation: invalidation)
    var complete = true
    let visited = host.table.pointee.forEachActiveBinding(process: 77) { device, pasid in
      if !machine.invalidateDeviceTranslations(
        device: device, pasid: pasid, base: sharedBase, size: 8192)
      { complete = false }
    }
    XCTAssertEqual(visited, 2)
    XCTAssertTrue(complete)
    XCTAssertEqual(first.pointee.invalidated.map { [$0.base, $0.size] }, [[sharedBase, 8192]])
    XCTAssertEqual(second.pointee.invalidated.map { [$0.base, $0.size] }, [[sharedBase, 8192]])
  }
}
