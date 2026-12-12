import TarwinGPU
@testable import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinObject
import XCTest

/// Behavioral tests of the exact memory lifetime of mediated-queue private
/// command storage. The queue, allocation, memory composition and memory
/// accountant are the real objects of their own contracts; only the family
/// command validation closure is a test predicate.
final class KMetalMediatedQueueMemoryCompositionTests: XCTestCase {
  /// Build one real charged system allocation, real mediated queue and real
  /// memory admission, all of exactly 8 KiB of private command storage.
  private func withValidatedMediatedQueue(
    charge: UInt64,
    useCapacity: Int = 64,
    _ body: (
      inout GpuAllocation, GpuKMetalMemoryAllocationAdmission, inout GpuMediatedQueue,
      inout KMetalMemoryAccountant, inout ProcessExecution, inout JobTree,
      borrowing GpuContextRegistry
    ) -> Void
  ) {
    withChargedSystemRingComposition(
      allocationBytes: compositionBytes, memoryPages: 3,
      entitlements: TarwinEntitlement.kmetal(1)!
    ) { allocation, proof, _, _, _, _, _, client, tree in
      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { slots in
        guard var contexts = GpuContextRegistry(slots: slots),
          let context = contexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute)
        else { return XCTFail("valid mediated-queue context rejected") }
        let storage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: Int(compositionBytes), alignment: 64)
        defer { storage.deallocate() }
        var lengthStorage = [UInt16](repeating: 0, count: 64)
        lengthStorage.withUnsafeMutableBufferPointer { lengths in
          guard var queue = GpuMediatedQueue(
            queue: 71, context: context, allocation: allocation,
            operation: GpuOperationClass.compute, slotBytes: 128,
            slots: storage, lengths: lengths, client: client, tree: tree)
          else { return XCTFail("valid mediated queue rejected") }
          withCompositionAccountant(useCapacity: useCapacity) { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
              accountant: &accountant,
              charge: charge)
            else { return XCTFail("mediated-queue allocation admission refused") }
            body(&allocation, admission, &queue, &accountant, &client, &tree, contexts)
          }
        }
      }
    }
  }

  func testPublicationReferencesWholePrivateStorageUntilDisconnectedAndDrained() {
    withValidatedMediatedQueue(charge: 0x9400) { _, admission, queue, accountant, _, _, _ in
      let publication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
        admission: admission, queue: queue, accountant: &accountant)
      guard case .published(let lease) = publication else {
        return XCTFail("exact mediated-queue memory publication refused: \(publication)")
      }
      XCTAssertEqual(lease.queue, 71)
      XCTAssertEqual(lease.bytes, compositionBytes)
      XCTAssertEqual(accountant.resolveUse(lease.execution)?.kind, .execution)
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant),
        "an empty but still usable queue generation can admit into storage whose reference ended")

      queue.disconnect()
      XCTAssertTrue(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant),
        "a drained mediated-queue generation cannot consume its reference twice")
    }
  }

  func testEndWaitsForEveryCopiedCommandByteToRetire() {
    withValidatedMediatedQueue(charge: 0x9401) {
      _, admission, queue, accountant, client, tree, contexts in
      let publication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
        admission: admission, queue: queue, accountant: &accountant)
      guard case .published(let lease) = publication else {
        return XCTFail("exact mediated-queue memory publication refused: \(publication)")
      }
      let command = [UInt8](repeating: 0x5A, count: 64)
      command.withUnsafeBytes { bytes in
        guard let submission = queue.submit(
          client: client, tree: tree, contexts: contexts, slotEpoch: compositionEpoch,
          bytes: bytes,
          validate: { privateCopy in
            privateCopy.count == 64 && privateCopy.allSatisfy { $0 == 0x5A }
          })
        else { return XCTFail("valid private command copy refused") }
        XCTAssertEqual(submission.allocation, leaseAllocationIdentity(accountant: accountant, lease: lease))
      }
      queue.disconnect()
      XCTAssertEqual(queue.count, 1)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant),
        "one copied command still in private storage must hold the execution reference")
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(queue.drain { _, bytes in bytes.count == 64 })
      XCTAssertEqual(queue.count, 0)
      XCTAssertTrue(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  private func leaseAllocationIdentity(
    accountant: borrowing KMetalMemoryAccountant,
    lease: GpuKMetalMediatedQueueLease
  ) -> UInt64 {
    guard let execution = accountant.resolveUse(lease.execution),
      let allocation = accountant.resolve(execution.allocation)
    else { return 0 }
    return allocation.allocation
  }

  func testPublicationRefusesAGenerationThatAlreadyConsumedStorage() {
    withValidatedMediatedQueue(charge: 0x9406) {
      _, admission, queue, accountant, client, tree, contexts in
      let command = [UInt8](repeating: 1, count: 64)
      command.withUnsafeBytes { bytes in
        XCTAssertNotNil(
          queue.submit(
            client: client, tree: tree, contexts: contexts, slotEpoch: compositionEpoch,
            bytes: bytes, validate: { _ in true }))
      }
      XCTAssertTrue(queue.drain { _, _ in true })
      XCTAssertEqual(queue.count, 0)
      XCTAssertEqual(queue.admittedCommands, 1)
      let publication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
        admission: admission, queue: queue, accountant: &accountant)
      guard case .refused(.wrongComposition) = publication else {
        return XCTFail("a queue generation that consumed storage before pinning published: \(publication)")
      }
      XCTAssertEqual(accountant.snapshot().useCount, 0,
        "late publication cannot retroactively cover already consumed command bytes")
    }
  }

  func testPublicationRefusesAnotherChargedAllocationComposition() {
    withValidatedMediatedQueue(charge: 0x9402) { _, admission, queue, accountant, _, _, _ in
      withChargedSystemComposition(allocationID: 241) { foreignAllocation, foreignProof, _ in
        guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
          allocation: foreignAllocation, backing: .system(foreignProof),
          adapter: compositionAdapterFacts, accountant: &accountant,
          charge: 0x9403)
        else { return XCTFail("foreign mediated-queue allocation admission refused") }
        let foreignPublication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
          admission: foreignAdmission, queue: queue, accountant: &accountant)
        guard case .refused(.wrongComposition) = foreignPublication else {
          return XCTFail("another charged allocation published as queue storage: \(foreignPublication)")
        }
        XCTAssertEqual(accountant.snapshot().useCount, 0,
          "a foreign allocation publishes no execution reference")

        let exactPublication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
          admission: admission, queue: queue, accountant: &accountant)
        guard case .published = exactPublication else {
          return XCTFail("the exact mediated-queue composition remained refused: \(exactPublication)")
        }
        XCTAssertEqual(accountant.snapshot().useCount, 1)
      }
    }
  }

  func testReferenceCapacityRefusalLeavesNoPartialQueueLease() {
    withValidatedMediatedQueue(charge: 0x9404, useCapacity: 1) {
      _, admission, queue, accountant, _, _, _ in
      guard let filler = accountant.beginUse(admission.ticket, kind: .firmware)
      else { return XCTFail("fixture could not occupy the reference slot") }
      let publication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
        admission: admission, queue: queue, accountant: &accountant)
      guard case .refused(.referenceCapacity) = publication else {
        return XCTFail("a full reference ledger did not refuse mediated-queue publication: \(publication)")
      }
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(accountant.endUse(filler))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  func testEndValidatesQueueGenerationAndTicketKindBeforeConsuming() {
    withValidatedMediatedQueue(charge: 0x9405) {
      allocation, admission, queue, accountant, client, tree, contexts in
      let publication = GpuKMetalMemoryComposition.publishMediatedQueueMemory(
        admission: admission, queue: queue, accountant: &accountant)
      guard case .published(let lease) = publication else {
        return XCTFail("exact mediated-queue memory publication refused: \(publication)")
      }
      guard let wrongKindUse = accountant.beginUse(admission.ticket, kind: .gpuTranslation)
      else { return XCTFail("fixture could not make a wrong-kind use") }
      let wrongKind = GpuKMetalMediatedQueueLease(
        queue: lease.queue, allocation: lease.allocation, process: lease.process,
        context: lease.context, device: lease.device, slotEpoch: lease.slotEpoch,
        bytes: lease.bytes, execution: wrongKindUse)
      queue.disconnect()
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          wrongKind, queue: queue, accountant: &accountant),
        "a wrong-kind ticket must not end queue execution memory")
      XCTAssertEqual(accountant.snapshot().useCount, 2)

      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { slots in
        guard var otherContexts = GpuContextRegistry(slots: slots),
          let otherContext = otherContexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute)
        else { return XCTFail("other context fixture rejected") }
        let otherStorage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: Int(compositionBytes), alignment: 64)
        defer { otherStorage.deallocate() }
        var otherLengthStorage = [UInt16](repeating: 0, count: 64)
        otherLengthStorage.withUnsafeMutableBufferPointer { lengths in
          // A second queue generation over the same allocation fixture cannot
          // be constructed legitimately after the first one's storage zeroing,
          // so make its fixed metadata distinct only in queue generation. Its
          // construction still exercises the real validator because the first
          // queue is only borrowed here and both storages are disjoint.
          guard var otherQueue = GpuMediatedQueue(
            queue: 72, context: otherContext, allocation: allocation,
            operation: GpuOperationClass.compute, slotBytes: 128,
            slots: otherStorage, lengths: lengths, client: client, tree: tree)
          else { return XCTFail("other mediated queue fixture rejected") }
          otherQueue.disconnect()
          XCTAssertFalse(
            GpuKMetalMemoryComposition.endMediatedQueueLease(
              lease, queue: otherQueue, accountant: &accountant),
            "another queue generation must not consume this generation's reference")
          XCTAssertEqual(accountant.snapshot().useCount, 2)
        }
      }

      XCTAssertTrue(
        GpuKMetalMemoryComposition.endMediatedQueueLease(
          lease, queue: queue, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 1,
        "only the exact execution reference drains; the wrong-kind fixture remains")
      XCTAssertTrue(accountant.endUse(wrongKindUse))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }
}
