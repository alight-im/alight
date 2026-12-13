import TarwinGPUMemory
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt
import XCTest

@testable import TarwinGPUMemoryKernel

/// The layer bridge must carry the exact device consumer, backing object and
/// publication permission between gpu-memory and memory-kernel. CPU evidence
/// is malformed on this path: accepting it would let a processor translation
/// masquerade as the PRI/ATS answer the device owner is waiting for.
final class SharedVirtualMemoryKernelTests: XCTestCase {
  fileprivate func object(_ evidence: UInt64, generation: UInt64) -> MemoryObjectHandle {
    guard let object = MemoryObjectHandle(
      coordinationObject: evidence, generation: generation)
    else {
      XCTFail("test object evidence must be representable")
      return MemoryObjectHandle(coordinationObject: 1, generation: 1)!
    }
    return object
  }

  func testPageRequestPublicationCrossesTheLayerFieldForField() {
    let handle = object(9, generation: 17)
    let directed = DirectedDevicePublication(
      consumer: .devicePageRequest(device: 44, pasid: 7, addressSpace: 91),
      pageBase: 0x40_000, object: handle, objectPage: 3,
      permission: .writable, cachePolicy: .writeBack, largePage: nil)

    guard let gpu = GpuSharedVirtualMemoryPublicationConversion.publication(directed)
    else {
      XCTFail("device publication was refused")
      return
    }

    XCTAssertEqual(gpu.consumer.kind, .devicePageRequest)
    XCTAssertEqual(gpu.consumer.device, 44)
    XCTAssertEqual(gpu.consumer.pasid, 7)
    XCTAssertEqual(gpu.consumer.addressSpace, 91)
    XCTAssertEqual(gpu.pageBase, directed.pageBase)
    XCTAssertEqual(gpu.object, handle)
    XCTAssertEqual(gpu.objectPage, 3)
    XCTAssertEqual(gpu.permission, .writable)
    XCTAssertEqual(gpu.cachePolicy, directed.cachePolicy)
    XCTAssertNil(gpu.largePage)
  }

  func testTranslatedAccessPublicationCrossesTheLayerFieldForField() {
    let handle = object(3, generation: 5)
    let directed = DirectedDevicePublication(
      consumer: .deviceTranslatedAccess(device: 10, pasid: 2, addressSpace: 30),
      pageBase: 0x80_000, object: handle, objectPage: 1,
      permission: .executable, cachePolicy: .writeCombining, largePage: nil)

    guard let gpu = GpuSharedVirtualMemoryPublicationConversion.publication(directed)
    else {
      XCTFail("device publication was refused")
      return
    }

    XCTAssertEqual(gpu.consumer.kind, .deviceTranslatedAccess)
    XCTAssertEqual(gpu.consumer.device, 10)
    XCTAssertEqual(gpu.consumer.pasid, 2)
    XCTAssertEqual(gpu.consumer.addressSpace, 30)
    XCTAssertEqual(gpu.permission, .executable)
    XCTAssertEqual(gpu.object, handle)
  }

  func testCpuConsumerPublicationIsRefused() {
    let directed = DirectedDevicePublication(
      consumer: .cpu(addressSpace: 91), pageBase: 0x40_000,
      object: object(9, generation: 17), objectPage: 0,
      permission: .readOnly, cachePolicy: .writeBack, largePage: nil)

    XCTAssertNil(GpuSharedVirtualMemoryPublicationConversion.publication(directed))
  }

  func testDeviceProofCrossesTheLayerFieldForField() {
    let gpuProof = GpuSharedVirtualDevicePublicationProof(
      consumer: GpuSharedVirtualConsumer(
        kind: .deviceTranslatedAccess, addressSpace: 30, device: 10, pasid: 2),
      pageBase: 0x80_000, permission: .readOnly)

    guard let proof = GpuSharedVirtualMemoryPublicationConversion.proof(gpuProof)
    else {
      XCTFail("device proof was refused")
      return
    }

    XCTAssertEqual(
      proof.consumer,
      .deviceTranslatedAccess(device: 10, pasid: 2, addressSpace: 30))
    XCTAssertEqual(proof.pageBase, 0x80_000)
    XCTAssertEqual(proof.permission, .readOnly)
  }
}

extension SharedVirtualMemoryKernelTests {
  private enum RecordingOperation: GpuSharedVirtualPublicationOperation {
    static func publish(
      _ publication: GpuSharedVirtualDevicePublication,
      publishSharedTable: () -> Bool
    ) -> GpuSharedVirtualDevicePublicationProof? {
      guard publishSharedTable() else { return nil }
      return GpuSharedVirtualDevicePublicationProof(
        consumer: publication.consumer, pageBase: publication.pageBase,
        permission: publication.permission)
    }
  }

  private enum InvalidProofOperation: GpuSharedVirtualPublicationOperation {
    static func publish(
      _ publication: GpuSharedVirtualDevicePublication,
      publishSharedTable: () -> Bool
    ) -> GpuSharedVirtualDevicePublicationProof? {
      guard publishSharedTable() else { return nil }
      return GpuSharedVirtualDevicePublicationProof(
        consumer: GpuSharedVirtualConsumer(
          kind: publication.consumer.kind, addressSpace: publication.consumer.addressSpace,
          device: 0, pasid: publication.consumer.pasid),
        pageBase: publication.pageBase, permission: publication.permission)
    }
  }

  private func directedPublication() -> DirectedDevicePublication {
    DirectedDevicePublication(
      consumer: .devicePageRequest(device: 44, pasid: 7, addressSpace: 91),
      pageBase: 0x40_000, object: object(9, generation: 17), objectPage: 3,
      permission: .writable, cachePolicy: .writeBack, largePage: nil)
  }

  func testPublisherReturnsExactProofAfterTheJointOperation() {
    var tableEntries = 0

    let proof = GpuSharedVirtualMemoryPublicationBridge<RecordingOperation>.publish(
      directedPublication(),
      publishSharedTable: {
        tableEntries += 1
        return true
      })

    XCTAssertEqual(tableEntries, 1)
    XCTAssertEqual(
      proof,
      DirectedDevicePublicationProof(
        consumer: .devicePageRequest(device: 44, pasid: 7, addressSpace: 91),
        pageBase: 0x40_000, permission: .writable))
  }

  func testPublisherRefusesCpuPublicationBeforeTheDeviceOperation() {
    let cpuPublication = DirectedDevicePublication(
      consumer: .cpu(addressSpace: 91), pageBase: 0x40_000,
      object: object(9, generation: 17), objectPage: 3,
      permission: .writable, cachePolicy: .writeBack, largePage: nil)

    XCTAssertNil(
      GpuSharedVirtualMemoryPublicationBridge<RecordingOperation>.publish(
        cpuPublication, publishSharedTable: { true }))
  }

  func testPublisherRefusesInvalidDeviceProof() {
    XCTAssertNil(
      GpuSharedVirtualMemoryPublicationBridge<InvalidProofOperation>.publish(
        directedPublication(), publishSharedTable: { true }))
  }
}
