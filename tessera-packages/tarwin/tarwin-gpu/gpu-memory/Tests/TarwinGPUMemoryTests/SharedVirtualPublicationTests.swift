import TarwinMM
import XCTest

@testable import TarwinGPUMemory

/// The fixed adapter dispatch a kernel composition's shared-virtual device
/// publication function uses to reach the IOMMU model owning the faulting
/// device group.
final class SharedVirtualPublicationTests: XCTestCase {
  private func table(capacity: Int) -> GpuSharedVirtualPublication {
    let storage = UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>.allocate(
      capacity: capacity)
    return GpuSharedVirtualPublication(entries: storage)
  }

  private func publication(device: UInt64 = 77, pasid: UInt32 = 19, page: UInt64 = 0x5000)
    -> GpuSharedVirtualDevicePublication
  {
    GpuSharedVirtualDevicePublication(
      consumer: .devicePageRequest(device: device, pasid: pasid, addressSpace: 44),
      pageBase: page, object: MemoryObjectHandle(coordinationObject: 1, generation: 2)!,
      objectPage: 0, permission: .writable, cachePolicy: .writeBack, largePage: nil)
  }

  func testRegisteredAdapterPublishesExactlyOnceAndProofEchoes() {
    let table = table(capacity: 4)
    let contextPointer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    contextPointer.initialize(to: 0)
    var adapterCalls = 0
    var sawContext = false
    XCTAssertTrue(
      table.register(group: 77, context: UnsafeMutableRawPointer(contextPointer)) {
        context, publication, publishShared in
        adapterCalls += 1
        sawContext = unsafe context.load(fromByteOffset: 0, as: UInt8.self) == 0
        XCTAssertEqual(publication.consumer.device, 77)
        XCTAssertTrue(publishShared())
        return GpuSharedVirtualDevicePublicationProof(
          consumer: publication.consumer, pageBase: publication.pageBase,
          permission: publication.permission)
      })

    var tableEdits = 0
    guard
      let proof = table.publish(publication(), publishSharedTable: {
        tableEdits += 1
        return true
      })
    else {
      XCTFail("the registered adapter did not publish")
      return
    }
    XCTAssertEqual(proof.consumer, publication().consumer)
    XCTAssertEqual(proof.pageBase, 0x5000)
    XCTAssertEqual(proof.permission, .writable)
    XCTAssertEqual(adapterCalls, 1)
    XCTAssertTrue(sawContext)
    XCTAssertEqual(tableEdits, 1)
  }

  func testUnregisteredMismatchedAndInvalidConsumersFailBeforePublication() {
    let table = table(capacity: 4)
    let contextPointer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    contextPointer.initialize(to: 0)
    XCTAssertTrue(
      table.register(group: 77, context: UnsafeMutableRawPointer(contextPointer)) {
        _, publication, publishShared in
        _ = publishShared()
        return GpuSharedVirtualDevicePublicationProof(
          consumer: publication.consumer, pageBase: publication.pageBase,
          permission: publication.permission)
      })

    var edits = 0
    XCTAssertNil(table.publish(publication(device: 78), publishSharedTable: {
      edits += 1
      return true
    }))
    let cpuPublication = GpuSharedVirtualDevicePublication(
      consumer: GpuSharedVirtualConsumer(
        kind: .devicePageRequest, addressSpace: 0, device: 77, pasid: 19),
      pageBase: 0x5000, object: MemoryObjectHandle(coordinationObject: 1, generation: 2)!,
      objectPage: 0, permission: .writable, cachePolicy: .writeBack, largePage: nil)
    XCTAssertNil(table.publish(cpuPublication, publishSharedTable: {
      edits += 1
      return true
    }))
    XCTAssertEqual(edits, 0)
  }

  func testDuplicateRegistrationAndMismatchedProofAreRefused() {
    let table = table(capacity: 2)
    let firstPointer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let secondPointer = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    firstPointer.initialize(to: 1)
    secondPointer.initialize(to: 2)
    XCTAssertTrue(
      table.register(group: 7, context: UnsafeMutableRawPointer(firstPointer)) {
        _, publication, publishShared in
        _ = publishShared()
        return GpuSharedVirtualDevicePublicationProof(
          consumer: publication.consumer, pageBase: publication.pageBase + 0x1000,
          permission: publication.permission)
      })
    XCTAssertFalse(
      table.register(group: 7, context: UnsafeMutableRawPointer(secondPointer)) {
        _, publication, publishShared in
        _ = publishShared()
        return GpuSharedVirtualDevicePublicationProof(
          consumer: publication.consumer, pageBase: publication.pageBase,
          permission: publication.permission)
      })

    var edits = 0
    XCTAssertNil(table.publish(publication(device: 7), publishSharedTable: {
      edits += 1
      return true
    }))
    // The adapter's exact contract violation is not publication evidence.
    // Its one table edit remains visible to the memory owner, which retries
    // or unwinds according to the directed fault operation.
    XCTAssertEqual(edits, 1)
  }
}
