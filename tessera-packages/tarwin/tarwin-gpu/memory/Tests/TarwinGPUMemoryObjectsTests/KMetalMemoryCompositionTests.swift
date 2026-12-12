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

/// Build the same real charged system-memory composition, keeping the exact
/// mapping facts, object headers and process key a user-mode queue ring
/// validation consumes, so the ring proof and the memory proof can only be
/// the one composition.
func withChargedSystemRingComposition(
  allocationID: UInt64 = 141,
  allocationBytes: UInt64 = compositionBytes,
  memoryPages: Int = 3,
  entitlements: UInt64 = 0,
  _ body: (
    inout GpuAllocation, GpuSystemMemoryCompositionProof, GpuSystemMemoryMappingFacts,
    UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>,
    UnsafeMutablePointer<ObjectHeader>, ProcessKey, inout ProcessExecution, inout JobTree
  ) -> Void
) {
  gpuMemoryAccounting(entitlements: entitlements) { client, driver, tree in
    guard case .installed(let name) = driver.install(client.header, rights: 0) else {
      return XCTFail()
    }
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    var allocation = GpuAllocation(id: allocationID, bytes: allocationBytes, backing: .system)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
        tree: tree, retire: noRetire))
    let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32)
    let (memoryObject, memory) = harness.anonymous(pages: memoryPages)
    defer { harness.releaseHeader(memory) }
    let buffer = harness.header(TarwinKind.dmaBuffer)
    let domain = harness.header(TarwinKind.iommuDomain)
    defer {
      harness.releaseHeader(buffer)
      harness.releaseHeader(domain)
    }
    guard memoryPages > 1, allocationBytes <= UInt64((memoryPages - 1) * testPageBytes),
      let facts = GpuSystemMemoryMappingFacts(
      mapping: 77, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
      domain: domain.pointee.koid, device: compositionDevice,
      offset: UInt64(testPageBytes), bytes: allocationBytes,
      ioAddress: 0x80_0000, access: .both),
      let required = GpuTranslationAccess(read: true, write: true, execute: false)
    else { return XCTFail() }
    guard case .valid(let proof) = GpuSystemMemoryComposition.validate(
      allocation: allocation, memoryObject: memoryObject, memory: memory,
      buffer: buffer, domain: domain, facts: facts,
      expectedDevice: compositionDevice, slotEpoch: compositionEpoch,
      requiredAccess: required, composition: harness.memory)
    else { return XCTFail("exact system composition refused") }
    body(&allocation, proof, facts, memory, buffer, domain, client.member, &client, &tree)
  }
}

/// Validate one system-memory submission ring of the fixture composition.
/// The doorbell grant and its designated page set are the real kernel
/// objects of the doorbell contract, never a restated page number.
func validateFixtureSubmissionRing(
  allocation: borrowing GpuAllocation,
  memory: UnsafePointer<ObjectHeader>, buffer: UnsafePointer<ObjectHeader>,
  domain: UnsafePointer<ObjectHeader>, facts: GpuSystemMemoryMappingFacts,
  process: ProcessKey, context: UInt64, queueOffset: UInt64,
  memoryBytes: UInt64 = UInt64(3 * testPageBytes)
) -> GpuUserQueueBinding? {
  guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64)
  else { return nil }
  let offsets = [UInt64(2 * testPageBytes), UInt64(3 * testPageBytes)]
  return offsets.withUnsafeBufferPointer { pages in
    guard let designated = DoorbellPageSet(
      storage: pages, apertureBytes: UInt64(4 * testPageBytes), pageBytes: UInt64(testPageBytes))
    else { return nil as GpuUserQueueBinding? }
    return GpuUserQueue.validateSystemSubmission(
      geometry: geometry, allocation: allocation, memory: memory,
      memoryBytes: memoryBytes, buffer: buffer, domain: domain,
      facts: facts, queueOffset: queueOffset, process: process, context: context,
      device: compositionDevice,
      doorbell: DoorbellGrant(process: process.id, page: UInt64(2 * testPageBytes), slotEpoch: compositionEpoch),
      designated: designated, liveEpoch: compositionEpoch)
  }
}

/// Validate one system-memory completion ring of the fixture composition.
func validateFixtureCompletionRing(
  allocation: borrowing GpuAllocation,
  memory: UnsafePointer<ObjectHeader>, buffer: UnsafePointer<ObjectHeader>,
  domain: UnsafePointer<ObjectHeader>, facts: GpuSystemMemoryMappingFacts,
  process: ProcessKey, context: UInt64, queueOffset: UInt64,
  memoryBytes: UInt64 = UInt64(3 * testPageBytes)
) -> GpuUserQueueBinding? {
  guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64)
  else { return nil }
  return GpuUserQueue.validateSystemCompletion(
    geometry: geometry, allocation: allocation, memory: memory,
    memoryBytes: memoryBytes, buffer: buffer, domain: domain,
    facts: facts, queueOffset: queueOffset, process: process, context: context,
    device: compositionDevice, liveEpoch: compositionEpoch)
}

/// Create the real kernel context proof used when independently validated
/// rings compose as one queue lane. The registry storage is fixture-local;
/// the proof is the value the queue validator consumes, not a client-named
/// context number.
func ringContextProof(
  client: borrowing ProcessExecution, tree: borrowing JobTree
) -> GpuContextProof? {
  var storage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
  return storage.withUnsafeMutableBufferPointer { slots in
    guard var registry = GpuContextRegistry(slots: slots)
    else { return nil as GpuContextProof? }
    return registry.create(
      client: client, tree: tree, adapter: compositionAdapterFacts,
      operations: GpuOperationClass.compute)
  }
}

private struct RecordingUserQueueLaneDrain: KMetalCommandQueueDrainEvidence {
  var polled: [KMetalCommandQueueDrainStep] = []
  var queues: [KMetalCommandQueueDescription] = []
  var refuseInvalidateOnce = false

  mutating func complete(
    _ step: KMetalCommandQueueDrainStep,
    queue: KMetalCommandQueueDescription
  ) -> Bool {
    if step == .invalidateMappings, refuseInvalidateOnce {
      refuseInvalidateOnce = false
      return false
    }
    polled.append(step)
    queues.append(queue)
    return true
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

  func testScanoutOwnershipHandsOffToTheCompositorExactly() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9200)
        else { return XCTFail() }
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
        guard let scanout = GpuKMetalMemoryComposition.beginScanout(
          admission: admission, accountant: &accountant)
        else { return XCTFail("scanout ownership of a live allocation refused") }
        XCTAssertEqual(scanout.allocation, admission.ticket)
        XCTAssertEqual(accountant.snapshot().useCount, 1)
        XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes,
          "scanout ownership references the unique charged payload")
        XCTAssertEqual(
          accountant.resolveUse(scanout.scanout)?.kind, .scanout)

        guard let compositor = GpuKMetalMemoryComposition.completeScanout(
          scanout, accountant: &accountant)
        else { return XCTFail("exact GPU completion handoff refused") }
        XCTAssertFalse(accountant.contains(scanout.scanout),
          "the scanout reference ends at the handoff, never after it")
        XCTAssertEqual(accountant.snapshot().useCount, 1,
          "the compositor reference begins before the scanout reference ends")
        XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
        XCTAssertEqual(
          accountant.resolveUse(compositor.compositor)?.kind, .compositor)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.endScanout(scanout, accountant: &accountant),
          "a consumed scanout lease must not end the compositor's ownership")
        XCTAssertEqual(accountant.snapshot().useCount, 1)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.completeScanout(scanout, accountant: &accountant) != nil,
          "a consumed scanout lease cannot transition a second frame")

        XCTAssertTrue(
          GpuKMetalMemoryComposition.releaseCompositor(compositor, accountant: &accountant))
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.releaseCompositor(compositor, accountant: &accountant),
          "a compositor release is consumed exactly once")
      }
    }
  }

  func testScanoutFailureEndsOwnershipWithoutAHandoff() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9201)
        else { return XCTFail() }
        guard let scanout = GpuKMetalMemoryComposition.beginScanout(
          admission: admission, accountant: &accountant)
        else { return XCTFail("scanout ownership of a live allocation refused") }
        XCTAssertTrue(
          GpuKMetalMemoryComposition.endScanout(scanout, accountant: &accountant),
          "an explicitly failed frame drains scanout ownership exactly")
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.endScanout(scanout, accountant: &accountant),
          "drained scanout ownership cannot drain twice")
        XCTAssertNil(
          GpuKMetalMemoryComposition.completeScanout(scanout, accountant: &accountant),
          "a failed frame never reaches the compositor")
      }
    }
  }

  func testScanoutRefusesWrongKindAndForeignTickets() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9202)
        else { return XCTFail() }
        guard let translationUse = accountant.beginUse(
          admission.ticket, kind: .gpuTranslation)
        else { return XCTFail("fixture use refused") }
        let wrongKind = GpuKMetalScanoutLease(
          allocation: admission.ticket, scanout: translationUse)
        XCTAssertNil(
          GpuKMetalMemoryComposition.completeScanout(wrongKind, accountant: &accountant),
          "a translation reference is not scanout ownership")
        XCTAssertFalse(
          GpuKMetalMemoryComposition.endScanout(wrongKind, accountant: &accountant))
        XCTAssertTrue(accountant.contains(translationUse),
          "a refused transition consumes nothing")

        withChargedSystemComposition(allocationID: allocation.id + 1) {
          foreignAllocation, foreignProof, _ in
          guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
            allocation: foreignAllocation, backing: .system(foreignProof),
            adapter: compositionAdapterFacts, accountant: &accountant,
            charge: 0x9203),
            let foreignScanout = accountant.beginUse(foreignAdmission.ticket, kind: .scanout)
          else { return XCTFail("foreign allocation fixture refused") }
          let foreign = GpuKMetalScanoutLease(
            allocation: admission.ticket, scanout: foreignScanout)
          XCTAssertNil(
            GpuKMetalMemoryComposition.completeScanout(foreign, accountant: &accountant),
            "one allocation's scanout use never transitions another allocation")
          XCTAssertFalse(
            GpuKMetalMemoryComposition.endScanout(foreign, accountant: &accountant))
          XCTAssertTrue(accountant.contains(foreignScanout))
          XCTAssertTrue(accountant.endUse(foreignScanout))
          XCTAssertTrue(accountant.endUse(translationUse))
        }
      }
    }
  }

  func testScanoutHandoffContinuesDuringChargeRetirement() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant(useCapacity: 1) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9204)
        else { return XCTFail() }
        guard let scanout = GpuKMetalMemoryComposition.beginScanout(
          admission: admission, accountant: &accountant)
        else { return XCTFail("scanout ownership of a live allocation refused") }
        XCTAssertEqual(
          accountant.retire(admission.ticket, chargeReleased: { true }), .draining,
          "scanout ownership keeps the charge counted while the frame is in flight")
        guard let compositor = GpuKMetalMemoryComposition.completeScanout(
          scanout, accountant: &accountant)
        else { return XCTFail("an in-flight frame could not reach compositor ownership") }
        XCTAssertFalse(accountant.contains(scanout.scanout),
          "the scanout generation is stale at the atomic handoff")
        XCTAssertEqual(accountant.snapshot().useCount, 1,
          "ownership transfer needs no additional fixed use slot")
        XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
        XCTAssertTrue(
          GpuKMetalMemoryComposition.releaseCompositor(compositor, accountant: &accountant))
        XCTAssertEqual(
          accountant.retire(admission.ticket, chargeReleased: { true }), .released,
          "the compositor release is the final drain evidence")
      }
    }
  }

  func testScanoutProtectionEvidenceIsExactAndPropagates() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9205, protected: true)
        else { return XCTFail() }
        XCTAssertNil(
          GpuKMetalMemoryComposition.beginScanout(admission: admission, accountant: &accountant),
          "protected memory never enters an unprotected scanout path")
        guard let scanout = GpuKMetalMemoryComposition.beginScanout(
          admission: admission, accountant: &accountant, protectedPath: true)
        else { return XCTFail("protected scanout with path evidence refused") }
        guard let compositor = GpuKMetalMemoryComposition.completeScanout(
          scanout, accountant: &accountant)
        else { return XCTFail("protected handoff refused") }
        XCTAssertEqual(
          accountant.resolveUse(compositor.compositor)?.protectedPath, true,
          "the compositor reference carries the scanout reference's evidence")
        XCTAssertTrue(
          GpuKMetalMemoryComposition.releaseCompositor(compositor, accountant: &accountant))
      }
    }
  }

  func testScanoutNeverLaundersUnprotectedMemoryThroughAProtectionClaim() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9206)
        else { return XCTFail() }
        XCTAssertNil(
          GpuKMetalMemoryComposition.beginScanout(
            admission: admission, accountant: &accountant, protectedPath: true),
          "unprotected memory must not carry protection evidence")
        XCTAssertEqual(accountant.snapshot().useCount, 0)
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

  /// Scanout admission, the compositor handoff and release are indexed
  /// generation operations. Their cost must not grow with the unrelated
  /// outstanding external-use population of the same ledger (the repository
  /// performance rule): a busy scanout or composition pipeline must never
  /// turn one frame's ownership transitions into a scan.
  func testScanoutLifecycleCostDoesNotScanUnrelatedUses() {
    withChargedSystemComposition { allocation, proof, _ in
      withCompositionAccountant(useCapacity: 512) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9207)
        else { return XCTFail() }
        var fillers: [KMetalMemoryUseTicket] = []
        func populate(_ count: Int) {
          while fillers.count < count {
            guard let filler = accountant.beginUse(admission.ticket, kind: .execution)
            else { return XCTFail("use population fixture refused") }
            fillers.append(filler)
          }
          while fillers.count > count {
            XCTAssertTrue(accountant.endUse(fillers.removeLast()))
          }
        }
        func cycleCost() -> Double {
          var best = UInt64.max
          for _ in 0..<8 {
            let rounds = 64
            let start = Self.nanoseconds()
            for _ in 0..<rounds {
              guard let scanout = GpuKMetalMemoryComposition.beginScanout(
                admission: admission, accountant: &accountant),
                let compositor = GpuKMetalMemoryComposition.completeScanout(
                  scanout, accountant: &accountant)
              else {
                XCTFail("scanout lifecycle refused during measurement")
                return .infinity
              }
              XCTAssertTrue(
                GpuKMetalMemoryComposition.releaseCompositor(compositor, accountant: &accountant))
            }
            best = min(best, Self.nanoseconds() - start)
          }
          return Double(best) / 64
        }
        populate(1)
        let few = cycleCost()
        populate(256)
        let populated = cycleCost()
        populate(0)
        print(
          "scanout/compositor lifecycle: \(few) ns beside one outstanding use, \(populated) ns beside 256")
        XCTAssertLessThan(populated, few * 3 + 200)
      }
    }
  }

  func testSystemQueueRingPublicationReferencesTheExactComposition() {
    withChargedSystemRingComposition { allocation, proof, facts, memory, buffer, domain, process, _, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9300)
        else { return XCTFail() }
        guard let submission = validateFixtureSubmissionRing(
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, process: process, context: 44, queueOffset: 0)
        else { return XCTFail("exact submission ring composition refused") }
        XCTAssertEqual(submission.allocation, allocation.id)
        XCTAssertEqual(submission.backingOffset, facts.offset)
        let publication = GpuKMetalMemoryComposition.publishQueueRingMemory(
          admission: admission, ring: submission, accountant: &accountant)
        guard case .published(let lease) = publication else {
          return XCTFail("exact ring memory publication refused: \(publication)")
        }
        XCTAssertEqual(lease.use, .submission)
        XCTAssertEqual(lease.allocation, admission.ticket)
        XCTAssertEqual(accountant.resolveUse(lease.translation)?.kind, .dmaTranslation)
        XCTAssertEqual(accountant.snapshot().useCount, 1)
        XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes,
          "a live ring references its one charged allocation without charging it again")
        XCTAssertEqual(accountant.snapshot().totalBytes, compositionBytes)

        XCTAssertTrue(
          GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant))
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant),
          "a drained ring lease cannot drain twice")

        guard let completion = validateFixtureCompletionRing(
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, process: process, context: 44, queueOffset: 640)
        else { return XCTFail("exact completion ring composition refused") }
        guard case .published(let completionLease) = GpuKMetalMemoryComposition
          .publishQueueRingMemory(admission: admission, ring: completion, accountant: &accountant)
        else { return XCTFail("completion ring memory publication refused") }
        XCTAssertEqual(completionLease.use, .completion)
        XCTAssertEqual(accountant.snapshot().useCount, 1)
        XCTAssertTrue(
          GpuKMetalMemoryComposition.endQueueRingLease(completionLease, accountant: &accountant))
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testQueueRingRefusesAnotherAllocationOrBacking() {
    withChargedSystemRingComposition { allocation, proof, facts, memory, buffer, domain, process, _, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9301)
        else { return XCTFail() }
        guard let submission = validateFixtureSubmissionRing(
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, process: process, context: 44, queueOffset: 0)
        else { return XCTFail("exact submission ring composition refused") }
        withChargedSystemComposition(allocationID: allocation.id + 1) {
          foreignAllocation, foreignProof, _ in
          guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
            allocation: foreignAllocation, backing: .system(foreignProof),
            adapter: compositionAdapterFacts, accountant: &accountant,
            charge: 0x9302)
          else { return XCTFail("foreign allocation fixture refused") }
          let publication = GpuKMetalMemoryComposition.publishQueueRingMemory(
            admission: foreignAdmission, ring: submission, accountant: &accountant)
          guard case .refused(.wrongComposition) = publication else {
            return XCTFail("a ring of one allocation published against another: \(publication)")
          }
          XCTAssertEqual(accountant.snapshot().useCount, 0,
            "a refused ring publication records no memory reference")
          // The same ring against its own admission's exact composition is
          // admitted, proving the refusal was the pairing rather than the ring.
          guard case .published(let lease) = GpuKMetalMemoryComposition.publishQueueRingMemory(
            admission: admission, ring: submission, accountant: &accountant)
          else { return XCTFail("the exact ring composition refused after the foreign one") }
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant))
        }
      }
    }
  }

  func testQueueRingEndRefusesWrongKindAndForeignTickets() {
    withChargedSystemRingComposition { allocation, proof, facts, memory, buffer, domain, process, _, _ in
      withCompositionAccountant { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: 0x9303)
        else { return XCTFail() }
        guard let submission = validateFixtureSubmissionRing(
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, process: process, context: 44, queueOffset: 0),
          case .published(let lease) = GpuKMetalMemoryComposition.publishQueueRingMemory(
            admission: admission, ring: submission, accountant: &accountant)
        else { return XCTFail("exact ring memory publication refused") }
        guard let firmwareUse = accountant.beginUse(admission.ticket, kind: .firmware)
        else { return XCTFail("fixture use refused") }
        let wrongKind = GpuKMetalQueueRingLease(
          allocation: admission.ticket, use: .submission, memoryUse: .dmaTranslation,
          translation: firmwareUse)
        XCTAssertFalse(
          GpuKMetalMemoryComposition.endQueueRingLease(wrongKind, accountant: &accountant),
          "a firmware reference is never ring translation lifetime")
        XCTAssertTrue(accountant.contains(firmwareUse))
        XCTAssertTrue(
          GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant))
        XCTAssertTrue(accountant.endUse(firmwareUse))
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testDeviceLocalQueueRingPublicationCarriesExecutionLifetime() {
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
      else { return XCTFail("device memory object was not registered") }
      let memoryObject = harness.publish(object)
      defer { harness.releaseHeader(memoryObject) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memoryObject,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }
      guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64)
      else { return XCTFail() }
      let offsets = [UInt64(2 * testPageBytes)]
      offsets.withUnsafeBufferPointer { pages in
        guard let designated = DoorbellPageSet(
          storage: pages, apertureBytes: UInt64(4 * testPageBytes), pageBytes: UInt64(testPageBytes))
        else { return XCTFail() }
        guard let ring = GpuUserQueue.validateDeviceLocalSubmission(
          geometry: geometry, allocation: allocation,
          memoryBase: apertureBase, memoryBytes: compositionBytes,
          table: table, queueOffset: 0, process: client.member, context: 44,
          device: compositionDevice,
          doorbell: DoorbellGrant(
            process: client.member.id, page: UInt64(2 * testPageBytes), slotEpoch: compositionEpoch),
          designated: designated, liveEpoch: compositionEpoch)
        else { return XCTFail("exact device-local ring composition refused") }
        withCompositionAccountant { accountant in
          guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
            allocation: allocation, backing: .deviceLocal(proof), adapter: compositionAdapterFacts,
            accountant: &accountant,
            charge: 0x9304)
          else { return XCTFail("device-local allocation admission refused") }
          let publication = GpuKMetalMemoryComposition.publishQueueRingMemory(
            admission: admission, ring: ring, accountant: &accountant)
          guard case .published(let lease) = publication else {
            return XCTFail("device-local ring memory publication refused: \(publication)")
          }
          XCTAssertEqual(accountant.resolveUse(lease.translation)?.kind, .execution,
            "device-local ring memory is execution memory of the device, never a DMA mapping")
          XCTAssertEqual(accountant.snapshot().useCount, 1)
          XCTAssertTrue(
            GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant))
          XCTAssertEqual(accountant.snapshot().useCount, 0)
        }
      }
    }
  }

  func testSharedVirtualQueueRingPublicationCarriesGpuTranslationLifetime() {
    withChargedSystemRingComposition(
      allocationBytes: UInt64(3 * testPageBytes), memoryPages: 4,
      entitlements: TarwinEntitlement.kmetal(1)!
    ) { allocation, proof, facts, memory, buffer, domain, process, client, tree in
      guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64),
        let spaceGeometry = GpuAddressSpaceGeometry(
          base: 0x1_0000_0000, bytes: 0x1_0000, pageBytes: UInt64(testPageBytes)),
        let mapping = GpuProcessMappingFacts(
          process: process, memory: memory.pointee.koid,
          address: spaceGeometry.base, offset: facts.offset, bytes: allocation.bytes,
          read: true, write: true, execute: false),
        let readWrite = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }
      var translationStorage = [GpuTranslationRecord](repeating: GpuTranslationRecord(), count: 2)
      translationStorage.withUnsafeMutableBufferPointer { records in
        guard var space = GpuAddressSpace(
          process: process, context: 44, device: compositionDevice, slotEpoch: compositionEpoch,
          kind: .sharedVirtual(pasid: 17), geometry: spaceGeometry, storage: records)
        else { return XCTFail("valid shared-virtual address space rejected") }
        guard space.mapShared(
          allocation: allocation, memory: memory, memoryBytes: UInt64(4 * testPageBytes),
          mapping: mapping, allocationOffset: 0, bytes: allocation.bytes,
          access: readWrite) != nil
        else { return XCTFail("valid shared allocation admission rejected") }
        let offsets = [UInt64(2 * testPageBytes)]
        offsets.withUnsafeBufferPointer { pages in
          guard let designated = DoorbellPageSet(
            storage: pages, apertureBytes: UInt64(4 * testPageBytes), pageBytes: UInt64(testPageBytes))
          else { return XCTFail() }
          guard let ring = GpuUserQueue.validateSharedVirtualSubmission(
            geometry: geometry, allocation: allocation, memory: memory,
            memoryBytes: UInt64(4 * testPageBytes), mapping: mapping, queueOffset: 0,
            space: space, process: process, context: 44, device: compositionDevice,
            doorbell: DoorbellGrant(
              process: process.id, page: UInt64(2 * testPageBytes), slotEpoch: compositionEpoch),
            designated: designated, liveEpoch: compositionEpoch)
          else { return XCTFail("exact shared-virtual ring composition refused") }
          XCTAssertEqual(ring.allocation, allocation.id)
          XCTAssertEqual(ring.backingOffset, facts.offset)
          withCompositionAccountant { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
              accountant: &accountant,
              charge: 0x9305)
            else { return XCTFail("shared-virtual allocation admission refused") }
            let publication = GpuKMetalMemoryComposition.publishQueueRingMemory(
              admission: admission, ring: ring, accountant: &accountant)
            guard case .published(let lease) = publication else {
              return XCTFail("shared-virtual ring memory publication refused: \(publication)")
            }
            XCTAssertEqual(lease.memoryUse, .gpuTranslation)
            XCTAssertEqual(
              accountant.resolveUse(lease.translation)?.kind, .gpuTranslation,
              "a shared-virtual ring holds the admitted process-memory GPU translation lifetime")
            XCTAssertEqual(accountant.snapshot().useCount, 1)
            XCTAssertEqual(accountant.snapshot().referencedBytes, allocation.bytes)
            XCTAssertTrue(
              GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant))
            XCTAssertEqual(accountant.snapshot().useCount, 0)
            XCTAssertFalse(
              GpuKMetalMemoryComposition.endQueueRingLease(lease, accountant: &accountant),
              "a drained shared-virtual ring lease cannot drain twice")

            guard facts.offset >= UInt64(testPageBytes),
              let wrongMapping = GpuProcessMappingFacts(
                process: process, memory: memory.pointee.koid,
                address: spaceGeometry.base, offset: facts.offset - UInt64(testPageBytes),
                bytes: allocation.bytes, read: true, write: true, execute: false)
            else { return XCTFail() }
            var wrongTranslationStorage = [GpuTranslationRecord](
              repeating: GpuTranslationRecord(), count: 2)
            wrongTranslationStorage.withUnsafeMutableBufferPointer { wrongRecords in
              guard var wrongSpace = GpuAddressSpace(
                process: process, context: 44, device: compositionDevice,
                slotEpoch: compositionEpoch, kind: .sharedVirtual(pasid: 18),
                geometry: spaceGeometry, storage: wrongRecords),
                wrongSpace.mapShared(
                  allocation: allocation, memory: memory, memoryBytes: UInt64(4 * testPageBytes),
                  mapping: wrongMapping, allocationOffset: 0, bytes: allocation.bytes,
                  access: readWrite) != nil,
                let wrongRing = GpuUserQueue.validateSharedVirtualSubmission(
                  geometry: geometry, allocation: allocation, memory: memory,
                  memoryBytes: UInt64(4 * testPageBytes), mapping: wrongMapping,
                  queueOffset: 0, space: wrongSpace, process: process, context: 44,
                  device: compositionDevice,
                  doorbell: DoorbellGrant(
                    process: process.id, page: UInt64(2 * testPageBytes),
                    slotEpoch: compositionEpoch),
                  designated: designated, liveEpoch: compositionEpoch)
              else { return XCTFail("object-offset-mismatched ring fixture rejected") }
              let wrongPublication = GpuKMetalMemoryComposition.publishQueueRingMemory(
                admission: admission, ring: wrongRing, accountant: &accountant)
              guard case .refused(.wrongComposition) = wrongPublication else {
                return XCTFail(
                  "a ring of another object-local payload offset published: \(wrongPublication)")
              }
              XCTAssertEqual(accountant.snapshot().useCount, 0,
                "a wrong shared-virtual payload publishes no memory reference")
            }
          }
        }
      }
    }
  }

  /// Build one disjoint submission/completion pair of one charged system
  /// allocation, through the kernel's real ring and pair validators. The
  /// allocation occupies three pages inside a four-page Memory object so two
  /// minimum-size rings fit without overlapping.
  private func withValidatedSystemQueuePair(
    charge: UInt64, useCapacity: Int = 64,
    _ body: (
      inout GpuAllocation, GpuKMetalMemoryAllocationAdmission, GpuUserQueuePair,
      inout KMetalMemoryAccountant
    ) -> Void
  ) {
    let allocationBytes = UInt64(3 * testPageBytes)
    let memoryBytes = UInt64(4 * testPageBytes)
    withChargedSystemRingComposition(
      allocationBytes: allocationBytes, memoryPages: 4,
      entitlements: TarwinEntitlement.kmetal(1)!
    ) { allocation, proof, facts, memory, buffer, domain, process, client, tree in
      guard let context = ringContextProof(client: client, tree: tree)
      else { return XCTFail("valid compute context rejected") }
      let ringBytes = UInt64(128 + 64 * 64)
      guard let submission = validateFixtureSubmissionRing(
        allocation: allocation, memory: memory, buffer: buffer, domain: domain,
        facts: facts, process: process, context: context.context, queueOffset: 0,
        memoryBytes: memoryBytes),
        let completion = validateFixtureCompletionRing(
          allocation: allocation, memory: memory, buffer: buffer, domain: domain,
          facts: facts, process: process, context: context.context, queueOffset: ringBytes,
          memoryBytes: memoryBytes),
        let pair = GpuUserQueue.validatePair(
          submission: submission, completion: completion, context: context,
          operations: GpuOperationClass.compute, client: client, tree: tree)
      else { return XCTFail("valid disjoint queue ring pair rejected") }
      withCompositionAccountant(useCapacity: useCapacity) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant,
          charge: charge)
        else { return XCTFail("queue pair allocation admission refused") }
        body(&allocation, admission, pair, &accountant)
      }
    }
  }

  func testQueuePairPublicationReferencesBothDirectionsExactly() {
    withValidatedSystemQueuePair(charge: 0x9306) { _, admission, pair, accountant in
      let publication = GpuKMetalMemoryComposition.publishQueuePairMemory(
        submissionAdmission: admission, completionAdmission: admission,
        pair: pair, accountant: &accountant)
      guard case .published(let lease) = publication else {
        return XCTFail("exact queue pair memory publication refused: \(publication)")
      }
      XCTAssertEqual(lease.submission.use, .submission)
      XCTAssertEqual(lease.completion.use, .completion)
      XCTAssertEqual(lease.submission.memoryUse, .dmaTranslation)
      XCTAssertEqual(lease.completion.memoryUse, .dmaTranslation)
      XCTAssertNotEqual(lease.submission.translation, lease.completion.translation,
        "each ring direction holds its own exact reference even in one allocation")
      XCTAssertEqual(accountant.snapshot().useCount, 2)
      XCTAssertEqual(
        accountant.snapshot().referencedBytes, UInt64(3 * testPageBytes),
        "two ring references of one allocation still reference its unique bytes once")
      XCTAssertEqual(accountant.snapshot().totalBytes, UInt64(3 * testPageBytes))

      XCTAssertTrue(
        GpuKMetalMemoryComposition.endQueuePairLease(lease, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endQueuePairLease(lease, accountant: &accountant),
        "a drained queue lane cannot consume either ring reference twice")
    }
  }

  func testQueuePairTeardownValidatesBothTicketsBeforeConsumingEither() {
    withValidatedSystemQueuePair(charge: 0x9308) { _, admission, pair, accountant in
      let publication = GpuKMetalMemoryComposition.publishQueuePairMemory(
        submissionAdmission: admission, completionAdmission: admission,
        pair: pair, accountant: &accountant)
      guard case .published(let lease) = publication else {
        return XCTFail("exact queue pair memory publication refused: \(publication)")
      }
      let wrongKindCompletion = GpuKMetalQueueRingLease(
        allocation: lease.completion.allocation, use: .completion,
        memoryUse: .gpuTranslation, translation: lease.completion.translation)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endQueuePairLease(
          GpuKMetalQueuePairLease(
            submission: lease.submission, completion: wrongKindCompletion),
          accountant: &accountant),
        "a wrong-kind completion ticket must not let the submission reference drain")
      XCTAssertEqual(accountant.snapshot().useCount, 2)
      XCTAssertEqual(
        accountant.snapshot().referencedBytes, UInt64(3 * testPageBytes))

      let wrongDirectionCompletion = GpuKMetalQueueRingLease(
        allocation: lease.completion.allocation, use: .submission,
        memoryUse: lease.completion.memoryUse, translation: lease.completion.translation)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endQueuePairLease(
          GpuKMetalQueuePairLease(
            submission: lease.submission, completion: wrongDirectionCompletion),
          accountant: &accountant),
        "direction evidence is part of the exact pair teardown")
      XCTAssertEqual(accountant.snapshot().useCount, 2)

      XCTAssertTrue(
        GpuKMetalMemoryComposition.endQueuePairLease(lease, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  func testQueuePairPublicationRollsBackSubmissionWhenCompletionCannotPublish() {
    withValidatedSystemQueuePair(charge: 0x9307, useCapacity: 1) {
      _, admission, pair, accountant in
      let publication = GpuKMetalMemoryComposition.publishQueuePairMemory(
        submissionAdmission: admission, completionAdmission: admission,
        pair: pair, accountant: &accountant)
      guard case .refused(.completion(.referenceCapacity)) = publication else {
        return XCTFail("a one-slot reference ledger did not refuse the completion ring: \(publication)")
      }
      XCTAssertEqual(accountant.snapshot().useCount, 0,
        "the unpublished lane keeps no submission reference behind")
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      XCTAssertEqual(accountant.snapshot().totalBytes, UInt64(3 * testPageBytes),
        "reference rollback never discards the charged allocation admission")
    }
  }

  /// Construct the command queue and lane tables over fixed storage for one
  /// already validated ring pair. The KMetal context names exactly the
  /// process, adapter, context and epoch of that kernel proof.
  private func withUserQueueLaneComposition(
    laneCapacity: Int = 8,
    queueCapacity: Int = 8,
    operations: UInt64 = KMetalOperation.compute,
    pair: GpuUserQueuePair,
    _ body: (
      inout GpuKMetalUserQueueLaneTable, inout KMetalCommandQueueTable,
      inout KMetalContext
    ) -> Void
  ) {
    var laneSlots = [GpuKMetalUserQueueLaneSlot](
      repeating: GpuKMetalUserQueueLaneSlot(), count: laneCapacity)
    var queueSlots = [KMetalCommandQueueSlot](
      repeating: KMetalCommandQueueSlot(), count: queueCapacity)
    laneSlots.withUnsafeMutableBufferPointer { laneSlots in
      queueSlots.withUnsafeMutableBufferPointer { queueSlots in
        guard var lanes = GpuKMetalUserQueueLaneTable(slots: laneSlots),
          var queues = KMetalCommandQueueTable(
            slots: queueSlots, adapter: compositionAdapter, admissionEpoch: 701,
            realtimeCapacity: 8, lowLatencyPresentationCapacity: 8, thermalOpen: true),
          var context = KMetalContext(
            process: pair.submission.process, adapter: compositionAdapter,
            id: pair.submission.context, epoch: pair.submission.slotEpoch,
            operations: operations)
        else { return XCTFail("user queue lane composition setup refused") }
        body(&lanes, &queues, &context)
      }
    }
  }

  func testUserQueueLanePublicationJoinsQueueAdmissionAndMemoryLifetime() {
    withValidatedSystemQueuePair(charge: 0x9400) { _, admission, pair, accountant in
      withUserQueueLaneComposition(pair: pair) { lanes, queues, context in
        let publication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false, workInterval: 91,
          queues: &queues, accountant: &accountant)
        guard case .published(let published) = publication else {
          return XCTFail("exact user queue lane publication refused: \(publication)")
        }
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(queues.count, 1)
        XCTAssertEqual(accountant.snapshot().useCount, 2)
        XCTAssertEqual(accountant.snapshot().referencedBytes, UInt64(3 * testPageBytes))
        let description = lanes.resolve(
          published.lane, context: context, queues: &queues)
        XCTAssertEqual(description?.process, pair.submission.process)
        XCTAssertEqual(description?.adapter, compositionAdapter)
        XCTAssertEqual(description?.context, pair.submission.context)
        XCTAssertEqual(description?.epoch, compositionEpoch)
        XCTAssertEqual(description?.engine, 9)
        XCTAssertEqual(description?.operations, KMetalOperation.compute)
        XCTAssertEqual(description?.priority, .default)
        XCTAssertEqual(description?.workInterval, 91)
        XCTAssertTrue(
          lanes.beginUse(
            published.lane, context: context, operations: KMetalOperation.compute,
            realtimeAuthority: false, queues: &queues))
        XCTAssertTrue(lanes.inUse(published.lane, queues: &queues))

        XCTAssertEqual(lanes.close(published.lane, queues: &queues), .draining)
        XCTAssertEqual(lanes.close(published.lane, queues: &queues), .refused,
          "close is not an idempotent memory-release or drain-completion hint")
        XCTAssertEqual(
          lanes.drainDescription(published.lane, queues: &queues)?.workInterval, 91,
          "closing keeps exact recovery evidence without admitting work")
        XCTAssertNil(
          lanes.resolve(published.lane, context: context, queues: &queues),
          "a closing lane admitted new work")
        XCTAssertFalse(
          lanes.beginUse(
            published.lane, context: context, operations: KMetalOperation.compute,
            realtimeAuthority: false, queues: &queues))
        var evidence = RecordingUserQueueLaneDrain()
        XCTAssertEqual(
          lanes.advanceDrain(
            published.lane, queues: &queues, evidence: &evidence, accountant: &accountant),
          .pending(.drainGpu),
          "execution use ownership blocks honest GPU drain")
        XCTAssertEqual(
          evidence.polled,
          [.stopNotifications, .stopInterrupts, .stopDeviceConsumption],
          "an incomplete earlier step is never skipped and GPU drain is not polled early")
        XCTAssertEqual(accountant.snapshot().useCount, 2,
          "client close and device-consumption stop never release ring memory")

        lanes.endUse(published.lane, queues: &queues)
        XCTAssertEqual(
          lanes.advanceDrain(
            published.lane, queues: &queues, evidence: &evidence, accountant: &accountant),
          .released)
        XCTAssertEqual(
          evidence.polled,
          [.stopNotifications, .stopInterrupts, .stopDeviceConsumption,
            .drainGpu, .drainCpu, .invalidateMappings],
          "the section 22.8 teardown steps ran in order exactly once")
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertNil(lanes.drainDescription(published.lane, queues: &queues))
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0,
          "both directions' references leave only after mapping invalidation")
        XCTAssertEqual(lanes.close(published.lane, queues: &queues), .refused)
        XCTAssertEqual(
          lanes.advanceDrain(
            published.lane, queues: &queues, evidence: &evidence, accountant: &accountant),
          .refused)

        let replacementPublication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false, workInterval: 91,
          queues: &queues, accountant: &accountant)
        guard case .published(let replacement) = replacementPublication else {
          return XCTFail("the released lane generation was not reusable: \(replacementPublication)")
        }
        XCTAssertNotEqual(replacement.lane, published.lane,
          "generation reuse resurrected the retired lane ticket")
        XCTAssertEqual(lanes.close(replacement.lane, queues: &queues), .draining)
        var replacementEvidence = RecordingUserQueueLaneDrain()
        XCTAssertEqual(
          lanes.advanceDrain(
            replacement.lane, queues: &queues, evidence: &replacementEvidence,
            accountant: &accountant),
          .released)
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testUserQueueLaneMemoryReleaseWaitsForMappingInvalidation() {
    withValidatedSystemQueuePair(charge: 0x9407) { _, admission, pair, accountant in
      withUserQueueLaneComposition(pair: pair) { lanes, queues, context in
        guard case .published(let published) = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        else { return XCTFail("exact user queue lane publication refused") }
        XCTAssertEqual(lanes.close(published.lane, queues: &queues), .draining)
        var evidence = RecordingUserQueueLaneDrain()
        evidence.refuseInvalidateOnce = true
        XCTAssertEqual(
          lanes.advanceDrain(
            published.lane, queues: &queues, evidence: &evidence, accountant: &accountant),
          .pending(.invalidateMappings),
          "memory release may not pass a failed device or IOMMU invalidation")
        XCTAssertEqual(
          evidence.polled,
          [.stopNotifications, .stopInterrupts, .stopDeviceConsumption,
            .drainGpu, .drainCpu],
          "invalidation failure leaves the completed earlier drain steps retired")
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(queues.count, 1)
        XCTAssertEqual(accountant.snapshot().useCount, 2,
          "GPU and CPU drain alone never release queue ring memory")
        XCTAssertEqual(accountant.snapshot().referencedBytes, UInt64(3 * testPageBytes))

        XCTAssertEqual(
          lanes.advanceDrain(
            published.lane, queues: &queues, evidence: &evidence, accountant: &accountant),
          .released)
        XCTAssertEqual(evidence.polled.last, .invalidateMappings,
          "the uncompleted invalidation step is retried without repeating completed steps")
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      }
    }
  }

  func testUserQueueLaneRefusesMismatchedGenerationFactsBeforePublication() {
    withValidatedSystemQueuePair(charge: 0x9401) { _, admission, pair, accountant in
      withUserQueueLaneComposition(pair: pair) { lanes, queues, context in
        let publication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .userInteractive, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        guard case .refused(.wrongComposition) = publication else {
          return XCTFail("a queue priority different from the ring pair published: \(publication)")
        }
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      }
    }
  }

  func testUserQueueLaneCapacityRefusalPublishesNoMemoryOrQueue() {
    withValidatedSystemQueuePair(charge: 0x9402) { _, admission, pair, accountant in
      withUserQueueLaneComposition(laneCapacity: 1, pair: pair) { lanes, queues, context in
        guard case .published = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        else { return XCTFail("first lane publication refused") }
        let publication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        guard case .refused(.laneCapacity) = publication else {
          return XCTFail("a full lane table admitted another generation: \(publication)")
        }
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(queues.count, 1)
        XCTAssertEqual(accountant.snapshot().useCount, 2,
          "capacity refusal happens before either memory reference is taken")
      }
    }
  }

  func testUserQueueLaneMemoryRefusalConsumesNoQueueGeneration() {
    withValidatedSystemQueuePair(charge: 0x9403, useCapacity: 1) {
      _, admission, pair, accountant in
      withUserQueueLaneComposition(pair: pair) { lanes, queues, context in
        let publication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        guard case .refused(.memory(.completion(.referenceCapacity))) = publication else {
          return XCTFail("memory publication failure was not preserved exactly: \(publication)")
        }
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testUserQueueLaneQueueAdmissionRefusalRollsBackMemoryExactly() {
    withValidatedSystemQueuePair(charge: 0x9404) { _, admission, pair, accountant in
      withUserQueueLaneComposition(
        operations: KMetalOperation.render, pair: pair
      ) { lanes, queues, context in
        let publication = lanes.publish(
          pair: pair, submissionAdmission: admission, completionAdmission: admission,
          context: context, engine: 9, operations: KMetalOperation.compute,
          priority: .default, realtimeAuthority: false,
          queues: &queues, accountant: &accountant)
        guard case .refused(.queueAdmission) = publication else {
          return XCTFail("a compute lane entered a render-only context: \(publication)")
        }
        XCTAssertEqual(lanes.count, 0)
        XCTAssertEqual(queues.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0,
          "queue refusal consumed the just-published pair memory lease")
        XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
        XCTAssertEqual(accountant.snapshot().totalBytes, UInt64(3 * testPageBytes),
          "rollback never discards admission of the charged allocation itself")
      }
    }
  }

  private static func laneBenchmarkNanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measureUserQueueLaneLifecycle(unrelatedQueues: Int, charge: UInt64) -> Double {
    var result = Double.infinity
    withValidatedSystemQueuePair(charge: charge) { _, admission, pair, accountant in
      withUserQueueLaneComposition(
        laneCapacity: 2, queueCapacity: unrelatedQueues + 2, pair: pair
      ) { lanes, queues, context in
        for _ in 0..<unrelatedQueues {
          guard queues.create(
            context: context, engine: 10, operations: KMetalOperation.compute,
            priority: .default, realtimeAuthority: false) != nil
          else { return XCTFail("unrelated queue population refused") }
        }
        let rounds = 200
        var best = UInt64.max
        for _ in 0..<8 {
          let start = Self.laneBenchmarkNanoseconds()
          for _ in 0..<rounds {
            let publication = lanes.publish(
              pair: pair, submissionAdmission: admission, completionAdmission: admission,
              context: context, engine: 9, operations: KMetalOperation.compute,
              priority: .default, realtimeAuthority: false,
              queues: &queues, accountant: &accountant)
            guard case .published(let published) = publication,
              lanes.close(published.lane, queues: &queues) == .draining
            else {
              XCTFail("user queue lane benchmark publication or close failed")
              return
            }
            var evidence = RecordingUserQueueLaneDrain()
            guard lanes.advanceDrain(
              published.lane, queues: &queues, evidence: &evidence,
              accountant: &accountant) == .released
            else {
              XCTFail("user queue lane benchmark drain failed")
              return
            }
          }
          best = min(best, Self.laneBenchmarkNanoseconds() - start)
        }
        XCTAssertEqual(accountant.snapshot().useCount, 0)
        result = Double(best) / Double(rounds)
      }
    }
    return result
  }

  func testUserQueueLaneLifecycleCostDoesNotScanUnrelatedQueues() {
    let few = measureUserQueueLaneLifecycle(unrelatedQueues: 2, charge: 0x9405)
    let many = measureUserQueueLaneLifecycle(unrelatedQueues: 256, charge: 0x9406)
    print(
      "user queue lane memory lifecycle: \(few) ns beside 2 queues, \(many) ns beside 256")
    XCTAssertLessThan(many, few * 3 + 200)
  }

}
