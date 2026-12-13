import Foundation
import TarwinGPU
@testable import TarwinGPUMemoryObjects
import TarwinKMetal
import XCTest

/// A presentation backend whose device answers are scripted exactly. The
/// memory composition tests therefore observe ownership at the same event
/// boundaries a real family backend would report, never by restating them.
private struct ScriptedPresentationBackend: KMetalPresentationBackend {
  var width: UInt32 = 4
  var height: UInt32 = 4
  var outputProtection: KMetalOutputProtection = .unprotected
  var submissions: [KMetalBackendSubmission] = []
  var events: [KMetalBackendEvent] = []
  var submitted: [KMetalBackendSource] = []
  var revoked = false
  var next: UInt64 = 0

  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64,
    source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    submitted.append(source)
    if !submissions.isEmpty { return submissions.removeFirst() }
    next += 1
    return .accepted(serial: next)
  }

  mutating func poll() -> KMetalBackendEvent {
    events.isEmpty ? .none : events.removeFirst()
  }

  mutating func revoke() { revoked = true }
}

private func presentationPowerOfTwoCovering(_ value: Int) -> Int {
  var result = 1
  while result < value { result <<= 1 }
  return result
}

private final class TimelinePinCounter {
  var began = 0
  var ended = 0
}

/// Construct one real charged system allocation, its memory-accountant
/// admission, a memory-backed 4x4 presentation texture and the composed
/// presentation queue. Every object crosses its real publication boundary;
/// only the family backend's device answers are scripted.
private func withMemoryBackedPresentation(
  useCapacity: Int = 64,
  allocationCapacity: Int = 32,
  bucketCapacity: Int = 64,
  operations: UInt64 = KMetalOperation.render,
  protected: Bool = false,
  backend: ScriptedPresentationBackend = ScriptedPresentationBackend(),
  _ body: (
    inout GpuKMetalPresentationMemoryQueue<ScriptedPresentationBackend>,
    inout KMetalMemoryAccountant,
    inout KMetalTextureTable,
    inout KMetalContext,
    GpuKMetalTextureLease,
    GpuKMetalMemoryAllocationAdmission
  ) -> Void
) {
  withChargedSystemComposition { allocation, proof, process in
    withCompositionAccountant(
      useCapacity: useCapacity,
      allocationCapacity: allocationCapacity,
      bucketCapacity: bucketCapacity
    ) { accountant in
      guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
        allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
        accountant: &accountant, charge: 0x9700, protected: protected)
      else { return XCTFail("allocation admission refused") }
      var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 4)
      textureSlots.withUnsafeMutableBufferPointer { textureSlots in
        let contextOperations = operations | (protected ? KMetalOperation.protected : 0)
        guard var textures = KMetalTextureTable(slots: textureSlots),
          var context = KMetalContext(
            process: process, adapter: compositionAdapter, id: 44,
            epoch: compositionEpoch, operations: contextOperations),
          let access = GpuTranslationAccess(read: true, write: true, execute: false),
          let placement = GpuKMetalTextureMemoryPlacement(
            allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
            translationAccess: access),
          let descriptor = GpuTextureDescriptor(
            width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
            sampleCount: 1, format: 17, layout: 3, compression: 0,
            memoryBytes: UInt64(testPageBytes))
        else { return XCTFail("presentation memory fixture setup refused") }
        let usage = KMetalTextureUsage.presentSource
          | (protected ? KMetalTextureUsage.protected : 0)
        let publication = GpuKMetalMemoryComposition.publishSystemTexture(
          admission: admission, proof: proof, context: context,
          textures: &textures, accountant: &accountant,
          binding: 0x91, descriptor: descriptor, usage: usage,
          placement: placement, installTexture: { _, _ in true })
        guard case .published(let lease) = publication else {
          return XCTFail("memory-backed presentation texture refused: \(publication)")
        }
        guard var queue = GpuKMetalPresentationMemoryQueue(
          context: context, backend: backend)
        else { return XCTFail("memory-composed presentation queue refused") }
        body(&queue, &accountant, &textures, &context, lease, admission)
      }
    }
  }
}

/// The presentation queue/frame lifecycle joined to allocation memory
/// lifetime.
final class KMetalPresentationMemoryCompositionTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func endTexture(
    _ lease: GpuKMetalTextureLease,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant
  ) {
    XCTAssertTrue(textures.destroy(lease.texture, drained: { true }))
    XCTAssertTrue(GpuKMetalMemoryComposition.endTextureLease(lease, accountant: &accountant))
  }

  func testClearFramesCarryNoAllocationReference() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, _ in
      let initialUses = accountant.snapshot().useCount
      guard case .submitted(let frame) = queue.present(
        .clear(0xff40_3020), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("clear presentation refused") }
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      queue.withBackend {
        $0.events.append(.rendered(serial: frame.serial))
        $0.events.append(.released(serial: frame.serial))
      }
      XCTAssertEqual(
        queue.poll(now: 2, textures: &textures, accountant: &accountant),
        GpuKMetalPresentationMemoryEvent(.gpuCompleted(frame, late: false), .none))
      XCTAssertEqual(
        queue.poll(now: 3, textures: &textures, accountant: &accountant),
        GpuKMetalPresentationMemoryEvent(.released(frame), .none))
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testFrameMemoryTransfersFromScanoutToCompositorOnlyAtGpuCompletion() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      guard case .submitted(let frame) = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("exact texture presentation refused") }
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      queue.withBackend { $0.events.append(.rendered(serial: frame.serial)) }
      let completed = queue.poll(now: 2, textures: &textures, accountant: &accountant)
      XCTAssertEqual(completed.event, .gpuCompleted(frame, late: false))
      XCTAssertEqual(completed.memory, .compositorBegan)
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertTrue(queue.compositorOwned)
      XCTAssertEqual(
        accountant.snapshot().useCount, initialUses + 1,
        "the scanout/compositor handoff neither dropped nor duplicated the reference")
      XCTAssertFalse(textures.inUse(lease.texture), "the finished copy still held the object")

      queue.withBackend { $0.events.append(.released(serial: frame.serial)) }
      let released = queue.poll(now: 3, textures: &textures, accountant: &accountant)
      XCTAssertEqual(released.event, .released(frame))
      XCTAssertEqual(released.memory, .compositorEnded)
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  func testQueueLossAfterGpuCompletionRetiresCompositorOwnershipOnlyAfterDrain() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      guard case .submitted(let frame) = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("exact texture presentation refused") }
      queue.withBackend { $0.events.append(.rendered(serial: frame.serial)) }
      XCTAssertEqual(
        queue.poll(now: 2, textures: &textures, accountant: &accountant).memory,
        .compositorBegan)
      XCTAssertTrue(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      queue.withBackend { $0.events.append(.fault) }
      XCTAssertEqual(
        queue.poll(now: 3, textures: &textures, accountant: &accountant).event,
        .queueLost)
      XCTAssertTrue(queue.compositorOwned,
        "transport loss must not fabricate compositor drain")
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { false }),
        .notDrained)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { true }),
        .retired(.compositorEnded))
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testValidationAndFullRingRefusalsRollScanoutMemoryBackBeforeReturning() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      let late = queue.present(
        .texture(lease, admission), deadline: 10, now: 10,
        context: context, textures: &textures, accountant: &accountant)
      XCTAssertEqual(late, .refused(.deadlinePassed))
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)

      queue.withBackend { $0.submissions.append(.full) }
      let full = queue.present(
        .texture(lease, admission), deadline: 20, now: 11,
        context: context, textures: &textures, accountant: &accountant)
      XCTAssertEqual(full, .refused(.queueFull))
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 1)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testForeignAllocationAdmissionNeverBeginsScanoutOrEncoding() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, _ in
      withChargedSystemComposition(allocationID: 142) { foreignAllocation, foreignProof, _ in
        guard case .admitted(let foreign) = GpuKMetalMemoryComposition.admit(
          allocation: foreignAllocation, backing: .system(foreignProof),
          adapter: compositionAdapterFacts, accountant: &accountant, charge: 0x9701)
        else { return XCTFail("foreign allocation admission refused") }
        let result = queue.present(
          .texture(lease, foreign), deadline: 20, now: 1,
          context: context, textures: &textures, accountant: &accountant)
        XCTAssertEqual(result, .memoryRefused(.wrongComposition))
        XCTAssertFalse(queue.scanoutOwned)
        XCTAssertEqual(accountant.snapshot().useCount, 2,
          "validation began scanout ownership of the foreign allocation")
        XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)
        endTexture(lease, textures: &textures, accountant: &accountant)
      }
    }
  }

  func testReferenceCapacityRefusalPreventsPublicationRatherThanUnowningAFrame() {
    var backend = ScriptedPresentationBackend()
    backend.submissions = []
    withMemoryBackedPresentation(useCapacity: 2, backend: backend) {
      queue, accountant, textures, context, lease, admission in
      let result = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      XCTAssertEqual(result, .memoryRefused(.scanoutUnavailable))
      XCTAssertTrue(queue.drawableAvailable)
      XCTAssertEqual(accountant.snapshot().useCount, 2,
        "the texture's own DMA and GPU translation references remain exact")
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0,
        "a frame entered the device before its memory ownership existed")
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testUncertainSubmissionFailureHoldsMemoryUntilPositiveRetirementDrain() {
    var backend = ScriptedPresentationBackend()
    backend.submissions = [.fault]
    withMemoryBackedPresentation(backend: backend) {
      queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      let pins = TimelinePinCounter()
      let signalPoint = KMetalTimelinePoint(timeline: 80, value: 4)
      XCTAssertNil(queue.signal(
        signalPoint, context: context,
        beginTimelineUse: { timeline in
          XCTAssertEqual(timeline, signalPoint.timeline)
          pins.began += 1
          return true
        }))
      let result = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant,
        endTimelineUse: { timeline in
          XCTAssertEqual(timeline, signalPoint.timeline)
          pins.ended += 1
        })
      XCTAssertEqual(result, .refused(.queueLost))
      XCTAssertEqual(pins.began, 1)
      XCTAssertEqual(pins.ended, 1,
        "immediate uncertain submission loss did not retire dropped timeline pins")
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertNotNil(queue.outstanding)
      XCTAssertTrue(queue.withBackend { $0.revoked })

      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { false }),
        .notDrained)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { true }),
        .retired(.scanoutEnded))
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertNil(queue.outstanding)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      XCTAssertEqual(pins.ended, 1,
        "retirement consumed a timeline pin already ended by submission loss")
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testFailedCompletionTransferPreservesExposureUntilPositiveRelease() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      guard case .submitted(let frame) = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("exact texture presentation refused") }
      queue.withBackend { $0.events.append(.rendered(serial: frame.serial)) }
      withCompositionAccountant { foreign in
        let completed = queue.poll(now: 2, textures: &textures, accountant: &foreign)
        XCTAssertEqual(completed.event, .gpuCompleted(frame, late: false))
        XCTAssertEqual(completed.memory, .memoryLeaseInvalid)
      }
      XCTAssertTrue(queue.memoryLeaseInvalid)
      XCTAssertTrue(queue.scanoutOwned,
        "a failed atomic handoff must not drop scanout ownership")
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      queue.withBackend { $0.events.append(.released(serial: frame.serial)) }
      let released = queue.poll(now: 3, textures: &textures, accountant: &accountant)
      XCTAssertEqual(released.event, .released(frame))
      XCTAssertEqual(released.memory, .scanoutEnded,
        "a failed atomic handoff must not leak the retained scanout reference")
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testForeignAccountantCannotRetireFrameMemoryAndClosesNewPresentation() {
    var backend = ScriptedPresentationBackend()
    backend.submissions = [.fault]
    withMemoryBackedPresentation(backend: backend) {
      queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      XCTAssertEqual(
        queue.present(
          .texture(lease, admission), deadline: 20, now: 1,
          context: context, textures: &textures, accountant: &accountant),
        .refused(.queueLost))
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      withCompositionAccountant { foreign in
        XCTAssertEqual(
          queue.retire(textures: &textures, accountant: &foreign, drained: { true }),
          .memoryLeaseInvalid)
      }
      XCTAssertTrue(queue.memoryLeaseInvalid)
      XCTAssertTrue(queue.scanoutOwned,
        "failed validation preserved the ownership ticket as corruption evidence")
      XCTAssertNotNil(queue.outstanding,
        "the foreign accountant must not release the object reference either")
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertEqual(
        queue.present(
          .clear(0), deadline: 30, now: 2,
          context: context, textures: &textures, accountant: &accountant),
        .memoryRefused(.memoryLeaseInvalid))
      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { true }),
        .retired(.scanoutEnded),
        "the sticky corruption flag must not prevent exact exposure reduction")
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertNil(queue.outstanding)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testANeverPublishedDeferredFrameReleasesScanoutMemoryAtDeadlineFailure() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      let waitPoint = KMetalTimelinePoint(timeline: 77, value: 3)
      XCTAssertNil(queue.wait(on: waitPoint, context: context))
      guard case .submitted(let frame) = queue.present(
        .texture(lease, admission), deadline: 10, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("deferred texture presentation refused") }
      XCTAssertEqual(frame.serial, 0)
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)

      let missed = queue.service(
        now: 10, textures: &textures, accountant: &accountant,
        reached: { _ in false }, signal: { _ in XCTFail("unsatisfied wait signaled") })
      XCTAssertEqual(missed.event, .deadlineMissed(frame))
      XCTAssertEqual(missed.memory, .scanoutEnded)
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0,
        "the deadline failure still reached the device")
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testDeferredPublicationCarriesScanoutMemoryToTheExactPublishedSerial() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      let waitPoint = KMetalTimelinePoint(timeline: 81, value: 6)
      XCTAssertNil(queue.wait(on: waitPoint, context: context))
      guard case .submitted(let waiting) = queue.present(
        .texture(lease, admission), deadline: 30, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("deferred texture presentation refused") }
      XCTAssertEqual(waiting.serial, 0)
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)

      let publishedEvent = queue.service(
        now: 2, textures: &textures, accountant: &accountant,
        reached: { $0 == waitPoint }, signal: { _ in })
      guard case .deferredPublication(let published) = publishedEvent.event
      else { return XCTFail("satisfied wait did not publish the memory-backed frame") }
      XCTAssertEqual(publishedEvent.memory, .none)
      XCTAssertEqual(published.signalValue, waiting.signalValue)
      XCTAssertNotEqual(published.serial, 0)
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertFalse(queue.compositorOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      queue.withBackend {
        $0.events.append(.rendered(serial: published.serial))
        $0.events.append(.released(serial: published.serial))
      }
      XCTAssertEqual(
        queue.poll(now: 3, textures: &textures, accountant: &accountant).memory,
        .compositorBegan)
      XCTAssertEqual(
        queue.poll(now: 4, textures: &textures, accountant: &accountant).memory,
        .compositorEnded)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testObjectBackedTimelinePinsEndExactlyOnceWhenEpochLossDropsThem() {
    withMemoryBackedPresentation { queue, accountant, textures, context, lease, admission in
      let pins = TimelinePinCounter()
      let waitPoint = KMetalTimelinePoint(timeline: 79, value: 2)
      XCTAssertNil(queue.wait(
        on: waitPoint, context: context,
        beginTimelineUse: { timeline in
          XCTAssertEqual(timeline, waitPoint.timeline)
          pins.began += 1
          return true
        }))
      XCTAssertEqual(pins.began, 1)
      guard case .submitted = queue.present(
        .texture(lease, admission), deadline: 20, now: 1,
        context: context, textures: &textures, accountant: &accountant)
      else { return XCTFail("deferred texture presentation refused") }
      XCTAssertTrue(queue.scanoutOwned)

      let lost = queue.epochEnded(
        textures: &textures, accountant: &accountant,
        endTimelineUse: { timeline in
          XCTAssertEqual(timeline, waitPoint.timeline)
          pins.ended += 1
        })
      if case .failed = lost.event {} else { XCTFail("epoch loss did not fail the waiting frame") }
      XCTAssertEqual(lost.memory, .none,
        "epoch loss is uncertain device evidence, never memory drain")
      XCTAssertEqual(pins.ended, 1)
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(
        queue.retire(textures: &textures, accountant: &accountant, drained: { true }),
        .retired(.scanoutEnded))
      XCTAssertEqual(pins.ended, 1,
        "retirement must not end an operation pin that epoch loss already consumed")
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  func testProtectedFrameMemoryFollowsTheProtectedPathAndDowngradeFailure() {
    var backend = ScriptedPresentationBackend()
    backend.outputProtection = .protected(level: 1)
    withMemoryBackedPresentation(
      operations: KMetalOperation.render | KMetalOperation.protected,
      protected: true,
      backend: backend
    ) { queue, accountant, textures, context, lease, admission in
      let initialUses = accountant.snapshot().useCount
      let waitPoint = KMetalTimelinePoint(timeline: 78, value: 1)
      XCTAssertNil(queue.wait(on: waitPoint, context: context))
      guard case .submitted(let frame) = queue.present(
        .texture(lease, admission), deadline: 30, now: 1,
        context: context, textures: &textures, accountant: &accountant,
        minimumProtectionLevel: 1, protectedPath: true)
      else { return XCTFail("protected texture presentation refused") }
      XCTAssertTrue(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses + 1)

      queue.withBackend { $0.outputProtection = .unprotected }
      let failed = queue.service(
        now: 2, textures: &textures, accountant: &accountant,
        reached: { $0 == waitPoint }, signal: { _ in })
      XCTAssertEqual(failed.event, .protectionFailed(frame))
      XCTAssertEqual(failed.memory, .scanoutEnded)
      XCTAssertFalse(queue.scanoutOwned)
      XCTAssertEqual(accountant.snapshot().useCount, initialUses)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0,
        "a downgraded protected frame reached plaintext scanout")
      endTexture(lease, textures: &textures, accountant: &accountant)
    }
  }

  private func measureLifecycle(population: Int) -> Double {
    var result = Double.infinity
    withChargedSystemComposition { allocation, proof, process in
      withCompositionAccountant(
        useCapacity: 8,
        allocationCapacity: population + 8,
        bucketCapacity: presentationPowerOfTwoCovering(max(64, population + 8))
      ) { accountant in
        guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
          allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
          accountant: &accountant, charge: 0x9710)
        else { return XCTFail("benchmark allocation admission refused") }
        for index in 0..<population {
          guard let filler = KMetalMemoryChargeProof(
            allocation: UInt64(0x6000 + index), process: process,
            adapter: compositionAdapter, epoch: compositionEpoch,
            charge: UInt64(0x6100 + index), bytes: UInt64(testPageBytes),
            backing: .system),
            accountant.admit(filler) != nil
          else { return XCTFail("unrelated allocation population refused") }
        }
        var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 2)
        textureSlots.withUnsafeMutableBufferPointer { textureSlots in
          guard var textures = KMetalTextureTable(slots: textureSlots),
            var context = KMetalContext(
              process: process, adapter: compositionAdapter, id: 44,
              epoch: compositionEpoch, operations: KMetalOperation.render),
            let access = GpuTranslationAccess(read: true, write: true, execute: false),
            let placement = GpuKMetalTextureMemoryPlacement(
              allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
              translationAccess: access),
            let descriptor = GpuTextureDescriptor(
              width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
              sampleCount: 1, format: 17, layout: 3, compression: 0,
              memoryBytes: UInt64(testPageBytes))
          else { return XCTFail("benchmark fixture setup refused") }
          guard case .published(let lease) = GpuKMetalMemoryComposition.publishSystemTexture(
            admission: admission, proof: proof, context: context,
            textures: &textures, accountant: &accountant,
            binding: 0x91, descriptor: descriptor,
            usage: KMetalTextureUsage.presentSource,
            placement: placement, installTexture: { _, _ in true }),
            var queue = GpuKMetalPresentationMemoryQueue(
              context: context, backend: ScriptedPresentationBackend())
          else { return XCTFail("benchmark texture or queue publication refused") }
          let rounds = 96
          var best = UInt64.max
          var checksum = UInt64(0)
          for _ in 0..<5 {
            let start = Self.nanoseconds()
            for _ in 0..<rounds {
              guard case .submitted(let frame) = queue.present(
                .texture(lease, admission), deadline: 1_000, now: 1,
                context: context, textures: &textures, accountant: &accountant)
              else { XCTFail("benchmark presentation refused"); return }
              queue.withBackend {
                $0.events.append(.rendered(serial: frame.serial))
                $0.events.append(.released(serial: frame.serial))
              }
              checksum &+= frame.serial
              _ = queue.poll(now: 2, textures: &textures, accountant: &accountant)
              _ = queue.poll(now: 3, textures: &textures, accountant: &accountant)
            }
            best = min(best, Self.nanoseconds() - start)
          }
          XCTAssertNotEqual(checksum, 0)
          endTexture(lease, textures: &textures, accountant: &accountant)
          result = Double(best) / Double(rounds)
        }
      }
    }
    return result
  }

  func testPresentationMemoryLifecycleCostDoesNotScanUnrelatedAllocations() {
    let few = measureLifecycle(population: 8)
    let many = measureLifecycle(population: 128)
    print("presentation frame memory lifecycle: \(few) ns beside 8 allocations, \(many) ns beside 128")
    XCTAssertLessThan(many, few * 3 + 200)
  }
}
