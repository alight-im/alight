import TarwinGPU
@testable import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinObject
import XCTest

/// Behavioral tests of sparse-region backing lifetimes. Bind and unbind use
/// the real residency table, charged allocation, Memory/DmaBuffer/IOMMU
/// proof and memory accountant; the installation callback composes memory
/// publication exactly as a driver must before reporting atomic visibility.
final class KMetalSparseMemoryCompositionTests: XCTestCase {
  private func withSystemSparseFixture(
    charge: UInt64,
    useCapacity: Int = 64,
    _ body: (
      inout GpuAllocation, GpuKMetalMemoryAllocationAdmission,
      inout GpuSparseResidency, GpuContextProof,
      inout KMetalMemoryAccountant, inout ProcessExecution, inout JobTree,
      UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>,
      UnsafeMutablePointer<ObjectHeader>, GpuSystemMemoryMappingFacts
    ) -> Void
  ) {
    withChargedSystemRingComposition(
      allocationBytes: compositionBytes, memoryPages: 3,
      entitlements: TarwinEntitlement.kmetal(1)!
    ) { allocation, proof, facts, memory, buffer, domain, _, client, tree in
      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { slots in
        guard var contexts = GpuContextRegistry(slots: slots),
          let context = contexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute),
          let geometry = GpuSparseGeometry(
            regionBytes: UInt64(testPageBytes), regionCount: 2, unbackedRead: .zero)
        else { return XCTFail("sparse fixture admission refused") }
        var regionRecords = [GpuSparseRegionRecord](repeating: GpuSparseRegionRecord(), count: 2)
        regionRecords.withUnsafeMutableBufferPointer { records in
          guard var sparse = GpuSparseResidency(
            process: client.member, context: context.context,
            device: compositionDevice, slotEpoch: compositionEpoch,
            geometry: geometry, storage: records)
          else { return XCTFail("sparse residency fixture refused") }
          withCompositionAccountant(useCapacity: useCapacity) { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
              accountant: &accountant,
              charge: charge)
            else { return XCTFail("sparse allocation admission refused") }
            body(
              &allocation, admission, &sparse, context, &accountant, &client, &tree,
              memory, buffer, domain, facts)
          }
        }
      }
    }
  }

  private func bindSystemRegion(
    _ sparse: inout GpuSparseResidency,
    region: UInt32 = 0,
    context: GpuContextProof,
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    allocation: borrowing GpuAllocation,
    memory: UnsafePointer<ObjectHeader>, buffer: UnsafePointer<ObjectHeader>,
    domain: UnsafePointer<ObjectHeader>, facts: GpuSystemMemoryMappingFacts,
    admission: GpuKMetalMemoryAllocationAdmission,
    accountant: inout KMetalMemoryAccountant,
    lease: inout GpuKMetalSparseBindingLease?,
    refusal: inout GpuKMetalSparseMemoryRefusal?
  ) -> GpuSparseBinding? {
    guard let access = GpuTranslationAccess(read: true, write: true, execute: false)
    else { return nil }
    return sparse.bindSystem(
      region: region,
      context: context, operations: GpuOperationClass.compute,
      client: client, tree: tree,
      allocation: allocation, memory: memory, memoryBytes: UInt64(3 * testPageBytes),
      buffer: buffer, domain: domain, facts: facts,
      allocationOffset: 0, access: access,
      installAtomically: { candidate in
        switch GpuKMetalMemoryComposition.publishSparseBindingMemory(
          admission: admission, binding: candidate,
          accountant: &accountant)
        {
        case .published(let published):
          lease = published
          return true
        case .refused(let reason):
          refusal = reason
          return false
        }
      })
  }

  func testSystemSparseBindingPinsMemoryUntilExactInvalidationDrains() {
    withSystemSparseFixture(charge: 0x9500) {
      allocation, admission, sparse, context, accountant, client, tree,
      memory, buffer, domain, facts in
      var lease: GpuKMetalSparseBindingLease?
      var refusal: GpuKMetalSparseMemoryRefusal?
      guard let binding = bindSystemRegion(
        &sparse, context: context, client: client, tree: tree,
        allocation: allocation, memory: memory, buffer: buffer, domain: domain,
        facts: facts, admission: admission, accountant: &accountant,
        lease: &lease, refusal: &refusal),
        let exactLease = lease
      else { return XCTFail("exact sparse memory publication refused: \(String(describing: refusal))") }
      XCTAssertNil(refusal)
      XCTAssertEqual(binding.allocation, allocation.id)
      XCTAssertEqual(accountant.resolveUse(exactLease.translation)?.kind, .gpuTranslation)
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)

      guard let wrongKindUse = accountant.beginUse(admission.ticket, kind: .firmware)
      else { return XCTFail("fixture could not make a wrong-kind use") }
      let wrongKindLease = GpuKMetalSparseBindingLease(
        binding: exactLease.binding, allocation: exactLease.allocation,
        process: exactLease.process, context: exactLease.context,
        device: exactLease.device, slotEpoch: exactLease.slotEpoch,
        translation: wrongKindUse)
      var wrongEnd = true
      XCTAssertFalse(
        sparse.unbind(region: 0, invalidateAtomically: { candidate in
          wrongEnd = GpuKMetalMemoryComposition.endSparseBindingLease(
            wrongKindLease, binding: candidate, accountant: &accountant)
          return wrongEnd
        }),
        "a wrong-kind ticket must not consume this binding's memory reference")
      XCTAssertFalse(wrongEnd)
      XCTAssertNotNil(sparse.binding(region: 0),
        "failed invalidation preserves the residency binding as drain evidence")
      XCTAssertEqual(accountant.snapshot().useCount, 2)

      var exactEnd = false
      XCTAssertTrue(
        sparse.unbind(region: 0, invalidateAtomically: { candidate in
          exactEnd = GpuKMetalMemoryComposition.endSparseBindingLease(
            exactLease, binding: candidate, accountant: &accountant)
          return exactEnd
        }))
      XCTAssertTrue(exactEnd)
      XCTAssertNil(sparse.binding(region: 0))
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(accountant.endUse(wrongKindUse))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
    }
  }

  func testSparsePublicationRefusesAnotherAllocationWithoutInstalling() {
    withSystemSparseFixture(charge: 0x9501) {
      allocation, _, sparse, context, accountant, client, tree,
      memory, buffer, domain, facts in
      withChargedSystemComposition(allocationID: 251) { foreignAllocation, foreignProof, _ in
        guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
          allocation: foreignAllocation, backing: .system(foreignProof),
          adapter: compositionAdapterFacts, accountant: &accountant,
          charge: 0x9502)
        else { return XCTFail("foreign sparse allocation admission refused") }
        var lease: GpuKMetalSparseBindingLease?
        var refusal: GpuKMetalSparseMemoryRefusal?
        XCTAssertNil(
          bindSystemRegion(
            &sparse, context: context, client: client, tree: tree,
            allocation: allocation, memory: memory, buffer: buffer, domain: domain,
            facts: facts, admission: foreignAdmission, accountant: &accountant,
            lease: &lease, refusal: &refusal),
          "the exact residency binding must not publish over another admitted allocation")
        XCTAssertNil(lease)
        XCTAssertEqual(refusal, .wrongComposition)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testSparsePublicationRefusesStaleOrRetiringAllocation() {
    withSystemSparseFixture(charge: 0x9503) {
      allocation, admission, sparse, context, accountant, client, tree,
      memory, buffer, domain, facts in
      XCTAssertEqual(
        accountant.retire(admission.ticket, chargeReleased: { false }),
        .draining)
      var lease: GpuKMetalSparseBindingLease?
      var refusal: GpuKMetalSparseMemoryRefusal?
      XCTAssertNil(
        bindSystemRegion(
          &sparse, context: context, client: client, tree: tree,
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, admission: admission, accountant: &accountant,
          lease: &lease, refusal: &refusal))
      XCTAssertEqual(refusal, .memoryLifetime)
      XCTAssertNil(lease)
      XCTAssertNil(sparse.binding(region: 0),
        "memory-publication refusal is installation failure before kernel residency evidence exists")
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  func testSparseReferenceCapacityLeavesNoResidencyOrUse() {
    withSystemSparseFixture(charge: 0x9504, useCapacity: 1) {
      allocation, admission, sparse, context, accountant, client, tree,
      memory, buffer, domain, facts in
      guard let filler = accountant.beginUse(admission.ticket, kind: .firmware)
      else { return XCTFail("fixture could not occupy the reference slot") }
      var lease: GpuKMetalSparseBindingLease?
      var refusal: GpuKMetalSparseMemoryRefusal?
      XCTAssertNil(
        bindSystemRegion(
          &sparse, context: context, client: client, tree: tree,
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, admission: admission, accountant: &accountant,
          lease: &lease, refusal: &refusal))
      XCTAssertEqual(refusal, .referenceCapacity)
      XCTAssertNil(lease)
      XCTAssertNil(sparse.binding(region: 0))
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(accountant.endUse(filler))
    }
  }
}

extension KMetalSparseMemoryCompositionTests {
  func testDeviceLocalSparseBindingUsesTheExactApertureObjectLifetime() {
    gpuMemoryAccounting(entitlements: TarwinEntitlement.kmetal(1)!) { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0)
      else { return XCTFail() }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 271, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let deviceStorage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      deviceStorage.initialize(repeating: DeviceMemoryRecord())
      defer {
        deviceStorage.deinitialize()
        deviceStorage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: deviceStorage, aperture: aperture, device: compositionDevice)
      else { return XCTFail("device aperture fixture refused") }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: false)
      else { return XCTFail("device memory object was not registered") }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }

      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { slots in
        guard var contexts = GpuContextRegistry(slots: slots),
          let context = contexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute),
          let geometry = GpuSparseGeometry(
            regionBytes: UInt64(testPageBytes), regionCount: 2, unbackedRead: .fault),
          let access = GpuTranslationAccess(read: true, write: true, execute: false)
        else { return XCTFail("device-local sparse fixture admission refused") }
        var regionRecords = [GpuSparseRegionRecord](repeating: GpuSparseRegionRecord(), count: 2)
        regionRecords.withUnsafeMutableBufferPointer { records in
          guard var sparse = GpuSparseResidency(
            process: client.member, context: context.context,
            device: compositionDevice, slotEpoch: compositionEpoch,
            geometry: geometry, storage: records)
          else { return XCTFail("device-local sparse residency refused") }
          withCompositionAccountant { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .deviceLocal(proof),
              adapter: compositionAdapterFacts, accountant: &accountant,
              charge: 0x9505)
            else { return XCTFail("device-local sparse allocation admission refused") }
            var lease: GpuKMetalSparseBindingLease?
            var refusal: GpuKMetalSparseMemoryRefusal?
            guard let binding = sparse.bindDeviceLocal(
              region: 1,
              context: context, operations: GpuOperationClass.compute,
              client: client, tree: tree,
              allocation: allocation,
              memoryBase: apertureBase, memoryBytes: compositionBytes,
              table: table,
              allocationOffset: 0, access: access,
              installAtomically: { candidate in
                switch GpuKMetalMemoryComposition.publishSparseBindingMemory(
                  admission: admission, binding: candidate, accountant: &accountant)
                {
                case .published(let published):
                  lease = published
                  return true
                case .refused(let reason):
                  refusal = reason
                  return false
                }
              }),
              let exactLease = lease
            else {
              return XCTFail(
                "device-local sparse memory publication refused: \(String(describing: refusal))")
            }
            XCTAssertNil(refusal)
            XCTAssertEqual(binding.region, 1)
            XCTAssertEqual(binding.device, compositionDevice)
            XCTAssertEqual(accountant.resolveUse(exactLease.translation)?.kind, .gpuTranslation)
            XCTAssertEqual(accountant.snapshot().useCount, 1)
            XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)

            var ended = false
            XCTAssertTrue(
              sparse.unbind(region: 1, invalidateAtomically: { candidate in
                ended = GpuKMetalMemoryComposition.endSparseBindingLease(
                  exactLease, binding: candidate, accountant: &accountant)
                return ended
              }))
            XCTAssertTrue(ended)
            XCTAssertNil(sparse.binding(region: 1))
            XCTAssertEqual(accountant.snapshot().useCount, 0)
            XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
          }
        }
      }
    }
  }
}
