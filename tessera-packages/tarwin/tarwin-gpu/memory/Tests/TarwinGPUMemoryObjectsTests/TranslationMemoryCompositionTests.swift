import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinObject
import XCTest

final class KMetalTranslationMemoryCompositionTests: XCTestCase {
  private let gpuBase = UInt64(0x2000_0000)

  private func translationSpace(
    process: ProcessKey, kind: GpuAddressSpaceKind,
    storage: UnsafeMutableBufferPointer<GpuTranslationRecord>
  ) -> GpuAddressSpace? {
    guard let geometry = GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1_0000, pageBytes: 0x1000)
    else { return nil }
    return GpuAddressSpace(
      process: process, context: 44, device: compositionDevice, slotEpoch: compositionEpoch,
      kind: kind, geometry: geometry, storage: storage)
  }

  func testSystemTranslationMemoryIsPinnedUntilExactInvalidationRemoval() {
    withChargedSystemRingComposition {
      allocation, proof, facts, memory, buffer, domain, process, _, _ in
      withCompositionAccountant(useCapacity: 4) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9100),
          let access = GpuTranslationAccess(read: true, write: true, execute: false)
        else { return XCTFail("memory admission refused") }
        let records = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 2)
        records.initialize(repeating: GpuTranslationRecord())
        defer {
          records.deinitialize()
          records.deallocate()
        }
        guard var space = translationSpace(process: process, kind: .driverManaged, storage: records),
          let translation = space.mapSystem(
            allocation: allocation, memory: memory,
            memoryBytes: UInt64(3 * testPageBytes), buffer: buffer, domain: domain,
            facts: facts, allocationOffset: 0, bytes: 4096,
            gpuAddress: gpuBase, access: access)
        else { return XCTFail("exact system translation rejected") }
        guard case .published(let lease) = GpuKMetalTranslationMemoryComposition
          .publishTranslationMemory(
            admission: admission, backing: .system(proof), space: space,
            translation: translation, accountant: &accountant)
        else { return XCTFail("translation memory publication refused") }
        XCTAssertEqual(lease.translation, translation)
        XCTAssertEqual(lease.process, process.id)
        XCTAssertEqual(lease.context, 44)
        XCTAssertEqual(lease.device, compositionDevice)
        XCTAssertEqual(lease.slotEpoch, compositionEpoch)
        XCTAssertEqual(accountant.useCount, 1)
        XCTAssertFalse(
          GpuKMetalTranslationMemoryComposition.endTranslationLease(
            lease, space: space, accountant: &accountant),
          "a translation still visible to device commands released its backing")
        XCTAssertEqual(accountant.useCount, 1)
        XCTAssertTrue(
          space.unmap(gpuAddress: gpuBase, bytes: 4096) { invalidated in
            XCTAssertEqual(invalidated, translation)
            return true
          })
        XCTAssertTrue(
          GpuKMetalTranslationMemoryComposition.endTranslationLease(
            lease, space: space, accountant: &accountant))
        XCTAssertEqual(accountant.useCount, 0)
      }
    }
  }

  func testSharedVirtualProcessMappingComposesTheSameChargedMemoryObject() {
    withChargedSystemRingComposition {
      allocation, proof, _, memory, _, _, process, _, _ in
      withCompositionAccountant(useCapacity: 4) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9100),
          let access = GpuTranslationAccess(read: true, write: true, execute: false),
          let mapping = GpuProcessMappingFacts(
            process: process, memory: proof.binding.memory, address: gpuBase,
            offset: UInt64(testPageBytes), bytes: allocation.bytes,
            read: true, write: true, execute: false)
        else { return XCTFail("memory admission refused") }
        let records = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 2)
        records.initialize(repeating: GpuTranslationRecord())
        defer {
          records.deinitialize()
          records.deallocate()
        }
        guard var space = translationSpace(
          process: process, kind: .sharedVirtual(pasid: 17), storage: records),
          let translation = space.mapShared(
            allocation: allocation, memory: memory,
            memoryBytes: UInt64(3 * testPageBytes), mapping: mapping,
            allocationOffset: 4096, bytes: 4096, access: access)
        else { return XCTFail("exact process mapping rejected") }
        guard case .published(let lease) = GpuKMetalTranslationMemoryComposition
          .publishTranslationMemory(
            admission: admission, backing: .system(proof), space: space,
            translation: translation, accountant: &accountant)
        else { return XCTFail("process-mapping memory publication refused") }
        XCTAssertEqual(accountant.useCount, 1)
        XCTAssertTrue(
          space.unmap(gpuAddress: gpuBase + 4096, bytes: 4096) { invalidated in
            invalidated == translation
          })
        XCTAssertTrue(
          GpuKMetalTranslationMemoryComposition.endTranslationLease(
            lease, space: space, accountant: &accountant))
        XCTAssertEqual(accountant.useCount, 0)
      }
    }
  }

  func testForeignAllocationAndReferenceCapacityAreRefusedWithoutAUse() {
    withChargedSystemRingComposition {
      allocation, proof, facts, memory, buffer, domain, process, _, _ in
      withCompositionAccountant(useCapacity: 2) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9100),
          let access = GpuTranslationAccess(read: true, write: true, execute: false)
        else { return XCTFail("memory admission refused") }
        let records = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 2)
        records.initialize(repeating: GpuTranslationRecord())
        defer {
          records.deinitialize()
          records.deallocate()
        }
        guard var space = translationSpace(process: process, kind: .driverManaged, storage: records),
          let translation = space.mapSystem(
            allocation: allocation, memory: memory,
            memoryBytes: UInt64(3 * testPageBytes), buffer: buffer, domain: domain,
            facts: facts, allocationOffset: 0, bytes: 4096,
            gpuAddress: gpuBase, access: access)
        else { return XCTFail("exact system translation rejected") }
        var foreign = translation
        foreign = GpuTranslation(
          gpuAddress: translation.gpuAddress, bytes: translation.bytes,
          allocation: translation.allocation + 1, allocationOffset: translation.allocationOffset,
          backing: translation.backing, access: translation.access)
        XCTAssertEqual(
          GpuKMetalTranslationMemoryComposition.publishTranslationMemory(
            admission: admission, backing: .system(proof), space: space,
            translation: foreign, accountant: &accountant),
          .refused(.wrongComposition))
        XCTAssertEqual(accountant.useCount, 0)
        guard let firstUse = accountant.beginUse(admission.ticket, kind: .cpuMapping),
          let secondUse = accountant.beginUse(admission.ticket, kind: .cpuMapping)
        else { return XCTFail("fixture use capacity refused") }
        XCTAssertEqual(
          GpuKMetalTranslationMemoryComposition.publishTranslationMemory(
            admission: admission, backing: .system(proof), space: space,
            translation: translation, accountant: &accountant),
          .refused(.referenceCapacity))
        XCTAssertEqual(accountant.useCount, 2)
        XCTAssertTrue(accountant.endUse(firstUse))
        XCTAssertTrue(accountant.endUse(secondUse))
      }
    }
  }
}
