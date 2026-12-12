import Foundation
import TarwinGPU
@testable import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinMM
import TarwinObject
import XCTest

let compositionDevice = UInt64(55)
let compositionEpoch = UInt64(9)
let compositionAdapter = UInt64(31)
var compositionAdapterFacts: GpuAdapterFacts {
  GpuAdapterFacts(
    adapter: compositionAdapter, device: compositionDevice, slotEpoch: compositionEpoch,
    supportedOperations: GpuOperationClass.compute, capabilities: 0, replacing: false)!
}
let compositionBytes = UInt64(2 * testPageBytes)
let readWriteObjectAccess = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite

func withCompositionAccountant(
  useCapacity: Int = 64,
  aliasCapacity: Int = 64,
  allocationCapacity: Int = 32,
  bucketCapacity: Int = 64,
  _ body: (inout KMetalMemoryAccountant) -> Void
) {
  var allocationSlots = [KMetalMemoryAllocationSlot](
    repeating: KMetalMemoryAllocationSlot(), count: allocationCapacity)
  var aliasSlots = [KMetalMemoryAliasSlot](repeating: KMetalMemoryAliasSlot(), count: aliasCapacity)
  var useSlots = [KMetalMemoryUseSlot](repeating: KMetalMemoryUseSlot(), count: useCapacity)
  var buckets = [Int32](repeating: -1, count: bucketCapacity)
  allocationSlots.withUnsafeMutableBufferPointer { allocationSlots in
    aliasSlots.withUnsafeMutableBufferPointer { aliasSlots in
      useSlots.withUnsafeMutableBufferPointer { useSlots in
        buckets.withUnsafeMutableBufferPointer { buckets in
          guard var accountant = KMetalMemoryAccountant(
            allocations: allocationSlots, aliases: aliasSlots, uses: useSlots,
            buckets: buckets, adapter: compositionAdapter, epoch: compositionEpoch,
            capacities: KMetalMemoryCapacities())
          else { return XCTFail("accountant setup refused") }
          body(&accountant)
        }
      }
    }
  }
}

private func withDriverSpace(
  process: UInt64,
  adapter: UInt64 = compositionAdapter,
  epoch: UInt64 = compositionEpoch,
  bufferCapacity: Int = 32,
  spaceBytes: UInt64 = 1 << 24,
  _ body: (inout KMetalBufferTable, inout KMetalAddressAllocator, inout KMetalContext) -> Void
) {
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: bufferCapacity)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: bufferCapacity + 8)
  bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
    addressSlots.withUnsafeMutableBufferPointer { addressSlots in
      guard var buffers = KMetalBufferTable(slots: bufferSlots),
        var space = KMetalAddressAllocator(
          base: 0x4000_0000_0000, bytes: spaceBytes, granuleBytes: UInt64(testPageBytes),
          slots: addressSlots),
        var context = KMetalContext(
          process: process, adapter: adapter, id: 44, epoch: epoch,
          operations: KMetalOperation.compute)
      else { return XCTFail("driver object setup refused") }
      body(&buffers, &space, &context)
    }
  }
}

/// Build one real charged allocation and one real exact Memory/DmaBuffer/IOMMU
/// validation proof. The test never synthesizes either side of the boundary.
func withChargedSystemComposition(
  allocationID: UInt64 = 141,
  access: GpuSystemMemoryAccess = .both,
  _ body: (inout GpuAllocation, GpuSystemMemoryCompositionProof, UInt64) -> Void
) {
  gpuMemoryAccounting { client, driver, tree in
    guard case .installed(let name) = driver.install(client.header, rights: 0) else {
      return XCTFail()
    }
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    var allocation = GpuAllocation(id: allocationID, bytes: compositionBytes, backing: .system)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
        tree: tree, retire: noRetire))
    let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32)
    let (memoryObject, memory) = harness.anonymous(pages: 3)
    defer { harness.releaseHeader(memory) }
    let buffer = harness.header(TarwinKind.dmaBuffer)
    let domain = harness.header(TarwinKind.iommuDomain)
    defer {
      harness.releaseHeader(buffer)
      harness.releaseHeader(domain)
    }
    guard let facts = GpuSystemMemoryMappingFacts(
      mapping: 77, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
      domain: domain.pointee.koid, device: compositionDevice,
      offset: UInt64(testPageBytes), bytes: compositionBytes,
      ioAddress: 0x80_0000, access: access),
      let required = GpuTranslationAccess(read: true, write: true, execute: false)
    else { return XCTFail() }
    guard case .valid(let proof) = GpuSystemMemoryComposition.validate(
      allocation: allocation, memoryObject: memoryObject, memory: memory,
      buffer: buffer, domain: domain, facts: facts,
      expectedDevice: compositionDevice, slotEpoch: compositionEpoch,
      requiredAccess: required, composition: harness.memory)
    else { return XCTFail("exact system composition refused") }
    body(&allocation, proof, client.header.pointee.koid)
  }
}

/// The composition boundary from kernel memory proofs to KMetal memory
/// pressure and buffer objects (Tarwin.md section 22.7 rules 1, 2 and 6).
final class KMetalMemoryCompositionTests: XCTestCase {
  func testAdmissionAndBufferPublicationUseOneExactComposition() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9000)
        else { return XCTFail("exact allocation admission refused") }
        XCTAssertEqual(admission.charge.allocation, allocation.id)
        XCTAssertEqual(admission.charge.process, process)
        XCTAssertEqual(admission.charge.adapter, compositionAdapter)
        XCTAssertEqual(admission.charge.epoch, compositionEpoch)
        XCTAssertEqual(admission.charge.bytes, compositionBytes)
        XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes)
        XCTAssertEqual(accountant.snapshot().systemBytes, compositionBytes)

        withDriverSpace(process: process) { buffers, space, context in
          var installed: [KMetalBufferTranslation] = []
          let publication = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x51, objectAccess: readWriteObjectAccess,
            installTranslation: { translation, _ in
              installed.append(translation)
              return true
            })
          guard case .published(let lease) = publication else {
            return XCTFail("exact buffer publication refused: \(publication)")
          }
          XCTAssertEqual(installed, [lease.translation])
          XCTAssertEqual(
            lease.placement,
            GpuKMetalBufferMemoryPlacement(allocationOffset: 0, bytes: compositionBytes))
          XCTAssertEqual(lease.translation.binding, 0x51)
          XCTAssertEqual(lease.translation.bytes, compositionBytes)
          XCTAssertEqual(lease.translation.access, readWriteObjectAccess)
          XCTAssertNotNil(lease.dmaTranslation)
          let description = buffers.resolve(lease.buffer, context: context)
          XCTAssertEqual(description?.address, lease.translation.address)
          XCTAssertNotNil(
            buffers.range(
              of: lease.buffer, offset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
              access: KMetalBufferAccess.deviceRead, context: context))
          XCTAssertNil(
            buffers.range(
              of: lease.buffer, offset: 0, bytes: compositionBytes + 1,
              access: KMetalBufferAccess.deviceRead, context: context))
          let snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.aliasCount, 1)
          XCTAssertEqual(snapshot.useCount, 2)
          XCTAssertEqual(snapshot.sharedBytes, compositionBytes)
          XCTAssertEqual(snapshot.referencedBytes, compositionBytes)
          XCTAssertEqual(snapshot.totalBytes, compositionBytes,
            "object aliases and translation uses never charge the allocation twice")

          XCTAssertEqual(
            buffers.close(
              lease.buffer, space: &space, drained: { true }, invalidated: { true }),
            .released)
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant))
          XCTAssertFalse(
            GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant),
            "an exact lease cannot be consumed twice")
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
          XCTAssertEqual(
            accountant.retire(admission.ticket, chargeReleased: { true }), .released)
          XCTAssertEqual(accountant.snapshot().totalBytes, 0)
          let stale = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x58, objectAccess: readWriteObjectAccess,
            installTranslation: { _, _ in true })
          guard case .refused(.memoryLifetime) = stale else {
            return XCTFail("a retired allocation ticket published memory: \(stale)")
          }
        }
      }
    }
  }

  func testBufferPlacementPublishesTheExactObjectLocalExtent() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9007)
        else { return XCTFail() }
        withDriverSpace(process: process) { buffers, space, context in
          let offset = UInt64(testPageBytes)
          guard let placement = GpuKMetalBufferMemoryPlacement(
            allocationOffset: offset, bytes: offset)
          else { return XCTFail("valid buffer placement refused") }
          var installedPlacements: [GpuKMetalBufferMemoryPlacement] = []
          let publication = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x59, objectAccess: readWriteObjectAccess,
            placement: placement,
            installTranslation: { translation, memoryPlacement in
              installedPlacements.append(memoryPlacement)
              return translation.bytes == placement.bytes
            })
          guard case .published(let lease) = publication else {
            return XCTFail("exact suballocation publication refused: \(publication)")
          }
          XCTAssertEqual(installedPlacements, [placement])
          XCTAssertEqual(lease.placement, placement)
          XCTAssertEqual(lease.translation.bytes, offset)
          XCTAssertEqual(buffers.resolve(lease.buffer, context: context)?.bytes, offset)
          XCTAssertNotNil(
            buffers.range(
              of: lease.buffer, offset: 0, bytes: offset,
              access: KMetalBufferAccess.deviceRead, context: context))
          XCTAssertNil(
            buffers.range(
              of: lease.buffer, offset: 0, bytes: offset + 1,
              access: KMetalBufferAccess.deviceRead, context: context))

          for refusedPlacement in [
            GpuKMetalBufferMemoryPlacement(allocationOffset: compositionBytes, bytes: 1),
            GpuKMetalBufferMemoryPlacement(allocationOffset: offset, bytes: offset + 1),
          ] {
            guard let refusedPlacement else { return XCTFail("placement construction refused") }
            let publication = GpuKMetalMemoryComposition.publishSystemBuffer(
              admission: admission, proof: proof, context: context,
              space: &space, buffers: &buffers, accountant: &accountant,
              binding: 0x5a, objectAccess: readWriteObjectAccess,
              placement: refusedPlacement,
              installTranslation: { _, _ in true })
            guard case .refused(.extentMismatch) = publication else {
              return XCTFail("out-of-allocation extent published: \(publication)")
            }
          }
          XCTAssertNil(GpuKMetalBufferMemoryPlacement(allocationOffset: .max, bytes: 1))
          XCTAssertEqual(accountant.snapshot().aliasCount, 1)
          XCTAssertEqual(accountant.snapshot().useCount, 2)
          XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes,
            "a suballocation aliases its one charged payload without charging it again")
          XCTAssertEqual(
            buffers.close(
              lease.buffer, space: &space, drained: { true }, invalidated: { true }),
            .released)
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant))
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testFailedTranslationInstallRollsBackEveryMemoryReference() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9001)
        else { return XCTFail() }
        withDriverSpace(process: process) { buffers, space, context in
          let publication = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x52, objectAccess: readWriteObjectAccess,
            installTranslation: { _, _ in false })
          guard case .refused(.objectRefused) = publication else {
            return XCTFail("failed install published or misreported: \(publication)")
          }
          XCTAssertEqual(buffers.count, 0)
          XCTAssertTrue(space.isEmpty)
          let snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.aliasCount, 0)
          XCTAssertEqual(snapshot.useCount, 0)
          XCTAssertEqual(snapshot.sharedBytes, 0)
          XCTAssertEqual(snapshot.referencedBytes, 0)
          XCTAssertEqual(snapshot.totalBytes, compositionBytes,
            "rollback ends object references while the unique allocation charge stays")
        }
      }
    }
  }

  func testPublicationRefusesForeignContextsAndWeakerMemoryAccess() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9002)
        else { return XCTFail() }
        withDriverSpace(process: process) { buffers, space, context in
          let writeOnly = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x53, objectAccess: KMetalBufferAccess.deviceWrite,
            installTranslation: { _, _ in true })
          guard case .refused(.accessMismatch) = writeOnly else {
            return XCTFail("weaker object rights were accepted: \(writeOnly)")
          }
        }
        withDriverSpace(process: process, adapter: compositionAdapter + 1) { buffers, space, context in
          let foreignAdapter = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x54, objectAccess: readWriteObjectAccess,
            installTranslation: { _, _ in true })
          guard case .refused(.wrongComposition) = foreignAdapter else {
            return XCTFail("another adapter reused the composition: \(foreignAdapter)")
          }
        }
        withDriverSpace(process: process, epoch: compositionEpoch + 1) { buffers, space, context in
          let oldEpoch = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x55, objectAccess: readWriteObjectAccess,
            installTranslation: { _, _ in true })
          guard case .refused(.wrongComposition) = oldEpoch else {
            return XCTFail("another epoch reused the composition: \(oldEpoch)")
          }
        }
        XCTAssertEqual(accountant.snapshot().aliasCount, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testReferenceCapacityRefusalLeavesNoHalfAcquiredLease() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant(useCapacity: 1) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9006)
        else { return XCTFail() }
        withDriverSpace(process: process) { buffers, space, context in
          let publication = GpuKMetalMemoryComposition.publishSystemBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x57, objectAccess: readWriteObjectAccess,
            installTranslation: { _, _ in true })
          guard case .refused(.referenceCapacity) = publication else {
            return XCTFail("exhausted reference storage published: \(publication)")
          }
          XCTAssertEqual(buffers.count, 0)
          XCTAssertTrue(space.isEmpty)
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
          XCTAssertEqual(accountant.snapshot().useCount, 0,
            "the DMA reference acquired first is rolled back when the GPU reference cannot be")
        }
      }
    }
  }

  func testBufferLeaseRefusesAForeignAllocationAlias() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9008)
        else { return XCTFail() }
        withChargedSystemComposition(allocationID: allocation.id + 1) {
          foreignAllocation, foreignProof, _ in
          guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
            allocation: foreignAllocation, backing: .system(foreignProof),
            adapter: compositionAdapterFacts, accountant: &accountant,
            charge: 0x9108),
            let foreignAlias = accountant.beginAlias(foreignAdmission.ticket)
          else { return XCTFail("foreign allocation fixture refused") }
          withDriverSpace(process: process) { buffers, space, context in
            guard case .published(let lease) = GpuKMetalMemoryComposition.publishSystemBuffer(
              admission: admission, proof: proof, context: context,
              space: &space, buffers: &buffers, accountant: &accountant,
              binding: 0x5b, objectAccess: readWriteObjectAccess,
              installTranslation: { _, _ in true })
            else { return XCTFail("exact buffer publication refused") }
            let mismatched = GpuKMetalBufferLease(
              buffer: lease.buffer, translation: lease.translation,
              placement: lease.placement, allocation: lease.allocation,
              alias: foreignAlias, dmaTranslation: lease.dmaTranslation,
              gpuTranslation: lease.gpuTranslation)
            XCTAssertFalse(
              GpuKMetalMemoryComposition.endBufferLease(mismatched, accountant: &accountant),
              "a foreign allocation alias must not satisfy this object's lease")
            XCTAssertEqual(accountant.snapshot().aliasCount, 2)
            XCTAssertEqual(accountant.snapshot().useCount, 2)
            XCTAssertEqual(
              buffers.close(
                lease.buffer, space: &space, drained: { true }, invalidated: { true }),
              .released)
            XCTAssertTrue(
              GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant))
            XCTAssertTrue(accountant.endAlias(foreignAlias))
            XCTAssertEqual(accountant.snapshot().aliasCount, 0)
            XCTAssertEqual(accountant.snapshot().useCount, 0)
          }
        }
      }
    }
  }

  func testDeviceLocalPublicationUsesApertureProofWithoutDmaLifetime() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 142, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      storage.initialize(repeating: DeviceMemoryRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: storage, aperture: aperture, device: compositionDevice)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: true)
      else { return XCTFail("device memory object was not registered") }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }

      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9100)
        else { return XCTFail("device-local allocation admission refused") }
        XCTAssertEqual(accountant.snapshot().deviceLocalBytes, compositionBytes)
        withDriverSpace(process: client.header.pointee.koid) { buffers, space, context in
          guard case .published(let lease) = GpuKMetalMemoryComposition.publishDeviceLocalBuffer(
            admission: admission, proof: proof, context: context,
            space: &space, buffers: &buffers, accountant: &accountant,
            binding: 0x56, objectAccess: readWriteObjectAccess,
            requiresCpuVisible: true,
            installTranslation: { _, _ in true })
          else { return XCTFail("device-local buffer publication refused") }
          XCTAssertNil(lease.dmaTranslation,
            "device-local memory has no DMA mapping reference")
          XCTAssertEqual(accountant.snapshot().useCount, 1)
          XCTAssertEqual(accountant.snapshot().aliasCount, 1)
          XCTAssertEqual(
            buffers.close(
              lease.buffer, space: &space, drained: { true }, invalidated: { true }),
            .released)
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant))
          XCTAssertEqual(accountant.snapshot().useCount, 0)
          XCTAssertEqual(accountant.snapshot().aliasCount, 0)
        }
      }
    }
  }

  func testDeviceLocalCpuMappingPairsApertureAliasWithChargeRetirement() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 143, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      storage.initialize(repeating: DeviceMemoryRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: storage, aperture: aperture, device: compositionDevice)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: true)
      else { return XCTFail("device memory object was not registered") }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }

      withCompositionAccountant(allocationCapacity: 128, bucketCapacity: 256) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9101)
        else { return XCTFail("device-local allocation admission refused") }
        withDriverSpace(process: client.header.pointee.koid) { _, _, context in
          guard let access = GpuDeviceCpuAccess(read: true, write: true)
          else { return XCTFail() }
          var installed: GpuDeviceCpuMapping? = nil
          let publication = GpuKMetalMemoryComposition.publishDeviceLocalCpuMapping(
            admission: admission, proof: proof, allocation: allocation,
            memory: memory, composition: harness.memory, table: &table,
            accountant: &accountant, process: client.member, context: context,
            access: access,
            installNeverExecutableDeviceMemory: { mapping in
              installed = mapping
              return true
            })
          guard case .published(let lease) = publication else {
            return XCTFail("exact CPU mapping publication refused: \(publication)")
          }
          XCTAssertEqual(installed, lease.mapping)
          XCTAssertEqual(lease.mapping.process, client.member.id)
          XCTAssertEqual(lease.mapping.context, context.id)
          XCTAssertEqual(lease.mapping.device, compositionDevice)
          XCTAssertEqual(lease.mapping.slotEpoch, compositionEpoch)
          XCTAssertEqual(accountant.snapshot().useCount, 1)
          XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
          XCTAssertEqual(
            accountant.retire(admission.ticket, chargeReleased: { true }), .draining,
            "a live CPU alias blocks process-charge retirement")
          var prematureChargeRelease = false
          XCTAssertEqual(
            GpuKMetalMemoryComposition.unbindDeviceLocalAllocation(
              admission: admission, proof: proof, allocation: &allocation,
              memory: memory, composition: harness.memory, table: &table,
              accountant: &accountant,
              deviceReferencesDrained: { _ in true },
              chargeReleased: {
                prematureChargeRelease = true
                return true
              }),
            .referencesOutstanding,
            "a live CPU alias also blocks aperture unbinding")
          XCTAssertFalse(prematureChargeRelease)

          var unmapped: GpuDeviceCpuMapping? = nil
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endDeviceCpuMappingLease(
              lease, table: &table, accountant: &accountant,
              unmapAndSynchronize: { mapping in
                unmapped = mapping
                return mapping.alias == lease.mapping.alias
              }))
          XCTAssertEqual(unmapped, lease.mapping)
          XCTAssertEqual(accountant.snapshot().useCount, 0)
          XCTAssertFalse(
            GpuKMetalMemoryComposition.endDeviceCpuMappingLease(
              lease, table: &table, accountant: &accountant,
              unmapAndSynchronize: { _ in true }),
            "one CPU alias and one memory reference cannot drain twice")
          var prematureCompletionPoll = false
          XCTAssertEqual(
            GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
              admission: admission, proof: proof, allocation: allocation,
              accountant: &accountant,
              chargeReleased: {
                prematureCompletionPoll = true
                return true
              }),
            .stillBound,
            "charge completion never precedes physical-aperture unbinding")
          XCTAssertFalse(prematureCompletionPoll)

          var drainedAllocation = UInt64(0)
          var chargeReleaseAsked = false
          let expectedAllocation = allocation.id
          XCTAssertEqual(
            GpuKMetalMemoryComposition.unbindDeviceLocalAllocation(
              admission: admission, proof: proof, allocation: &allocation,
              memory: memory, composition: harness.memory, table: &table,
              accountant: &accountant,
              deviceReferencesDrained: { allocationID in
                drainedAllocation = allocationID
                return allocationID == expectedAllocation
              },
              chargeReleased: {
                chargeReleaseAsked = true
                return false
              }),
            .chargeDraining,
            "a missing kernel charge release leaves bytes counted after unbind")
          XCTAssertEqual(drainedAllocation, allocation.id)
          XCTAssertTrue(chargeReleaseAsked,
            "the kernel charge question follows physical-aperture unbinding")
          XCTAssertFalse(allocation.hasDeviceMemoryBinding)
          XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes)
          XCTAssertEqual(accountant.snapshot().retiringBytes, compositionBytes)

          var retryReleaseAsked = false
          XCTAssertEqual(
            GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
              admission: admission, proof: proof, allocation: allocation,
              accountant: &accountant,
              chargeReleased: {
                retryReleaseAsked = true
                return false
              }),
            .chargeDraining,
            "the completion path retries exactly the outstanding kernel evidence")
          XCTAssertTrue(retryReleaseAsked)
          XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes)

          // Completion retries are indexed generation-ticket operations: their
          // cost must not grow when unrelated live allocations crowd the same
          // accountant. The false charge answer keeps the target in its real
          // draining state, so every timed iteration exercises validation and
          // retirement rather than a cheap already-released refusal.
          var fewBest = UInt64.max
          for _ in 0..<6 {
            let start = Self.nanoseconds()
            for _ in 0..<32 {
              guard GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
                admission: admission, proof: proof, allocation: allocation,
                accountant: &accountant,
                chargeReleased: { false }) == .chargeDraining
              else { XCTFail("completion state changed during measurement"); return }
            }
            fewBest = min(fewBest, Self.nanoseconds() - start)
          }
          let few = Double(fewBest) / 32
          for index in 0..<100 {
            guard let filler = KMetalMemoryChargeProof(
              allocation: UInt64(0x8000 + index), process: client.header.pointee.koid,
              adapter: compositionAdapter, epoch: compositionEpoch,
              charge: UInt64(0x1000 + index), bytes: UInt64(testPageBytes),
              backing: .system),
              accountant.admit(filler) != nil
            else { XCTFail("unrelated allocation population refused"); return }
          }
          var manyBest = UInt64.max
          for _ in 0..<6 {
            let start = Self.nanoseconds()
            for _ in 0..<32 {
              guard GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
                admission: admission, proof: proof, allocation: allocation,
                accountant: &accountant,
                chargeReleased: { false }) == .chargeDraining
              else { XCTFail("completion state changed during measurement"); return }
            }
            manyBest = min(manyBest, Self.nanoseconds() - start)
          }
          let many = Double(manyBest) / 32
          print(
            "device-local charge completion: \(few) ns beside one allocation, \(many) ns beside 101")
          XCTAssertLessThan(many, few * 3 + 200)

          // Positive charge-release evidence can already have retired the
          // allocation owner: kernel footprint release is the terminal owner
          // transition, not merely a boolean the accountant holds. Completion
          // therefore has to use the exact admission/accountant process
          // composition rather than demanding the optional live charged-process
          // projection still exist.
          let retiredAllocation = allocation.id
          XCTAssertTrue(
            footprint.release(
              &allocation, nonGpu: client.member.fixedFootprint, tree: tree,
              isRetired: { $0 == retiredAllocation }))
          XCTAssertNil(allocation.chargedProcess)
          XCTAssertEqual(allocation.chargedProcessIdentity?.id, client.member.id)

          XCTAssertEqual(
            GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
              admission: admission, proof: proof, allocation: allocation,
              accountant: &accountant,
              chargeReleased: { true }),
            .released)
          XCTAssertEqual(accountant.snapshot().totalBytes, UInt64(100 * testPageBytes))
          XCTAssertEqual(accountant.snapshot().deviceLocalBytes, 0)
          XCTAssertEqual(accountant.snapshot().retiringBytes, 0)

          var releasedPoll = false
          XCTAssertEqual(
            GpuKMetalMemoryComposition.completeDeviceLocalChargeRetirement(
              admission: admission, proof: proof, allocation: allocation,
              accountant: &accountant,
              chargeReleased: {
                releasedPoll = true
                return true
              }),
            .wrongComposition)
          XCTAssertFalse(releasedPoll, "retirement is consumed exactly once")
        }
      }
    }
  }

  func testCpuMappingRefusalRollsBackMemoryReference() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 144, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      storage.initialize(repeating: DeviceMemoryRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: storage, aperture: aperture, device: compositionDevice)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: true)
      else { return XCTFail() }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail() }

      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9102)
        else { return XCTFail() }
        withDriverSpace(process: client.header.pointee.koid) { _, _, context in
          guard let access = GpuDeviceCpuAccess(read: true, write: true)
          else { return XCTFail() }
          let failedInstall = GpuKMetalMemoryComposition.publishDeviceLocalCpuMapping(
            admission: admission, proof: proof, allocation: allocation,
            memory: memory, composition: harness.memory, table: &table,
            accountant: &accountant, process: client.member, context: context,
            access: access,
            installNeverExecutableDeviceMemory: { _ in false })
          guard case .refused(.mappingRefused) = failedInstall else {
            return XCTFail("a failed platform install published: \(failedInstall)")
          }
          XCTAssertEqual(accountant.snapshot().useCount, 0,
            "the memory reference acquired before installation was rolled back")
        }
        withDriverSpace(process: client.header.pointee.koid + 1) { _, _, foreignContext in
          guard let access = GpuDeviceCpuAccess(read: true, write: true)
          else { return XCTFail() }
          let foreign = GpuKMetalMemoryComposition.publishDeviceLocalCpuMapping(
            admission: admission, proof: proof, allocation: allocation,
            memory: memory, composition: harness.memory, table: &table,
            accountant: &accountant, process: client.member, context: foreignContext,
            access: access,
            installNeverExecutableDeviceMemory: { _ in true })
          guard case .refused(.wrongComposition) = foreign else {
            return XCTFail("another process context mapped the allocation: \(foreign)")
          }
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testOneAllocationNeverEntersThePressureLedgerTwice() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9003)
        else { return XCTFail() }
        guard case .refused(.accountantRefused) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9004)
        else { return XCTFail("a second charge of one payload was admitted") }
        XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes)
      }
    }
  }

  func testAdmissionBindsKernelDeviceToDriverAdapterAndEpoch() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard let foreignDevice = GpuAdapterFacts(
          adapter: compositionAdapter, device: compositionDevice + 1,
          slotEpoch: compositionEpoch, supportedOperations: GpuOperationClass.compute,
          capabilities: 0, replacing: false),
          let foreignAdapter = GpuAdapterFacts(
            adapter: compositionAdapter + 1, device: compositionDevice,
            slotEpoch: compositionEpoch, supportedOperations: GpuOperationClass.compute,
            capabilities: 0, replacing: false),
          let foreignEpoch = GpuAdapterFacts(
            adapter: compositionAdapter, device: compositionDevice,
            slotEpoch: compositionEpoch + 1, supportedOperations: GpuOperationClass.compute,
            capabilities: 0, replacing: false),
          let replacing = GpuAdapterFacts(
            adapter: compositionAdapter, device: compositionDevice,
            slotEpoch: compositionEpoch, supportedOperations: GpuOperationClass.compute,
            capabilities: 0, replacing: true)
        else { return XCTFail() }
        for facts in [foreignDevice, foreignAdapter, foreignEpoch, replacing] {
          guard case .refused(.compositionMismatch) = GpuKMetalMemoryComposition.admit(
            allocation: allocation, backing: .system(proof), adapter: facts,
            accountant: &accountant, charge: 0x9007)
          else { return XCTFail("foreign or replacing adapter facts were admitted") }
        }
        XCTAssertEqual(accountant.snapshot().allocationCount, 0)
        XCTAssertEqual(accountant.snapshot().totalBytes, 0)
      }
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measureCpuMappingLifecycle(population: Int) -> Double {
    var result = Double.infinity
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 180, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(
        objects: 8, frames: 160, physicalPages: 8...150)
      let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(
        capacity: population + 4)
      storage.initialize(repeating: DeviceMemoryRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      let apertureBytes = UInt64(142 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: apertureBytes,
        cpuBase: apertureBase, cpuBytes: apertureBytes,
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: storage, aperture: aperture, device: compositionDevice)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: true)
      else { return XCTFail("device memory object was not registered") }
      for index in 0..<population {
        XCTAssertTrue(
          table.register(
            base: apertureBase + UInt64((2 + index) * testPageBytes),
            bytes: UInt64(testPageBytes), cpuVisible: false))
      }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }

      withCompositionAccountant(useCapacity: 128, aliasCapacity: 8) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9180)
        else { return XCTFail() }
        withDriverSpace(process: client.header.pointee.koid) { _, _, context in
          guard let access = GpuDeviceCpuAccess(read: true, write: true)
          else { return XCTFail() }
          let cycles = 64
          var best = UInt64.max
          for _ in 0..<8 {
            let start = Self.nanoseconds()
            for _ in 0..<cycles {
              let publication = GpuKMetalMemoryComposition.publishDeviceLocalCpuMapping(
                admission: admission, proof: proof, allocation: allocation,
                memory: memory, composition: harness.memory, table: &table,
                accountant: &accountant, process: client.member, context: context,
                access: access,
                installNeverExecutableDeviceMemory: { _ in true })
              guard case .published(let lease) = publication else {
                return XCTFail("standing CPU mapping publication refused")
              }
              XCTAssertTrue(
                GpuKMetalMemoryComposition.endDeviceCpuMappingLease(
                  lease, table: &table, accountant: &accountant,
                  unmapAndSynchronize: { _ in true }))
            }
            best = min(best, Self.nanoseconds() - start)
          }
          result = Double(best) / Double(cycles)
        }
      }
    }
    return result
  }

  /// CPU-alias publication and drain are indexed compositions. Their cost
  /// must not turn into a scan of unrelated registered aperture objects as
  /// the device-memory population grows (the repository performance rule).
  func testCpuMappingLifecycleCostDoesNotScanUnrelatedApertureObjects() {
    let few = measureCpuMappingLifecycle(population: 1)
    let many = measureCpuMappingLifecycle(population: 64)
    print("device-local CPU mapping lifecycle: \(few) ns beside 1 object, \(many) ns beside 64")
    XCTAssertLessThan(many, few * 3 + 200)
  }

  /// Publication, object close and lease drain are indexed table operations.
  /// Their cost must not grow with the unrelated live buffer population of
  /// the same address space (the repository performance rule).
  func testPublicationLifecycleCostDoesNotScanUnrelatedBuffers() {
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant(useCapacity: 320, aliasCapacity: 160) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9005)
        else { return XCTFail() }
        withDriverSpace(process: process, bufferCapacity: 96) { buffers, space, context in
          var retained = [GpuKMetalBufferLease?](repeating: nil, count: 128)
          var retainedHead = 0
          var retainedCount = 0
          var nextBinding = UInt64(0x6000)
          func publishOne() -> Bool {
            guard retainedCount < retained.count else { return false }
            let binding = nextBinding
            nextBinding += 1
            guard case .published(let lease) = GpuKMetalMemoryComposition.publishSystemBuffer(
              admission: admission, proof: proof, context: context,
              space: &space, buffers: &buffers, accountant: &accountant,
              binding: binding, objectAccess: readWriteObjectAccess,
              installTranslation: { _, _ in true })
            else { return false }
            retained[(retainedHead + retainedCount) % retained.count] = lease
            retainedCount += 1
            return true
          }
          func closeOldest() -> Bool {
            guard retainedCount != 0, let lease = retained[retainedHead] else { return false }
            retained[retainedHead] = nil
            retainedHead = (retainedHead + 1) % retained.count
            retainedCount -= 1
            guard buffers.close(
              lease.buffer, space: &space, drained: { true }, invalidated: { true }) == .released,
              GpuKMetalMemoryComposition.endBufferLease(lease, accountant: &accountant)
            else { return false }
            return true
          }
          for _ in 0..<64 { XCTAssertTrue(publishOne()) }
          func cycleCost() -> Double {
            var best = UInt64.max
            for _ in 0..<8 {
              let rounds = 64
              let start = Self.nanoseconds()
              for _ in 0..<rounds {
                XCTAssertTrue(closeOldest())
                XCTAssertTrue(publishOne())
              }
              best = min(best, Self.nanoseconds() - start)
            }
            return Double(best) / 64
          }
          _ = cycleCost()
          let populated = cycleCost()
          while retainedCount > 1 { XCTAssertTrue(closeOldest()) }
          let few = cycleCost()
          while retainedCount != 0 { XCTAssertTrue(closeOldest()) }
          print(
            "memory-backed buffer publication lifecycle: \(few) ns beside one live buffer, \(populated) ns beside 64 live buffers")
          XCTAssertLessThan(populated, few * 3 + 200)
        }
      }
    }
  }
}
