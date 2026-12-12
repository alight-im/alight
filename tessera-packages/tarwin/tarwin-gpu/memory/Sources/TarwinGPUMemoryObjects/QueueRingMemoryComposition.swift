import TarwinGPU
import TarwinKMetal

/// Why memory-backed publication of one user-mode queue ring was refused.
/// The cases are exact composition failures, not client wire errors.
public enum GpuKMetalQueueRingRefusal: Equatable {
  /// The allocation ticket is stale or retiring, or the accountant record
  /// does not resolve.
  case memoryLifetime
  /// The ring's validated backing is not the exact charged allocation,
  /// memory composition, process, device or slot epoch the admission
  /// carries, or a device-local ring is not CPU-visible registered aperture
  /// memory as Tarwin.md section 22.8 rule 5 requires.
  case wrongComposition
  /// The memory accountant had no fixed reference slot for the translation
  /// or execution lifetime the ring needs.
  case referenceCapacity
}

/// The result of publishing the memory lifetime of one user-mode queue ring.
public enum GpuKMetalQueueRingPublication: Equatable {
  case published(GpuKMetalQueueRingLease)
  case refused(GpuKMetalQueueRingRefusal)

  public var lease: GpuKMetalQueueRingLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact memory lifetime of one published user-mode queue ring (Tarwin.md
/// section 22.8 rule 5 with section 22.7 rule 2). A ring is not an object:
/// it has no client reference whose close begins a drain, so the charge of
/// the allocation its fixed bytes came from stays referenced by exactly one
/// external use for the ring's whole published life. The use kind is the
/// device access path the validated backing proves: a system-memory ring in
/// a driver-managed address space is reached through its DMA translation, a
/// device-local ring is execution memory of the device itself, and a
/// shared-virtual ring is reached through the admitted process-memory GPU
/// translation whose PASID retirement order the address-space owner drains.
/// Ending the lease is explicit after queue teardown has stopped doorbells,
/// interrupts and device consumption, drained GPU and CPU access and
/// invalidated the mapping, never before.
public struct GpuKMetalQueueRingLease: Equatable {
  public let allocation: KMetalMemoryAllocationTicket
  /// Which direction of the lane this ring carries. A completion ring's
  /// lifetime never substitutes for a submission ring's.
  public let use: GpuUserQueueUse
  /// Which external-use lifetime class the ring holds. Keeping the exact
  /// class in the lease makes teardown consume the reference publication
  /// admitted rather than any same-allocation reference of a coincidental
  /// kind.
  public let memoryUse: KMetalMemoryUseKind
  public let translation: KMetalMemoryUseTicket

  internal init(
    allocation: KMetalMemoryAllocationTicket, use: GpuUserQueueUse,
    memoryUse: KMetalMemoryUseKind, translation: KMetalMemoryUseTicket
  ) {
    self.allocation = allocation
    self.use = use
    self.memoryUse = memoryUse
    self.translation = translation
  }
}

/// Why memory-backed publication of the two rings of one user-mode queue
/// lane was refused. The direction names the ring whose exact composition
/// failed; a completion refusal after submission publication rolls the
/// submission reference back before the refusal becomes visible.
public enum GpuKMetalQueuePairRefusal: Equatable {
  case submission(GpuKMetalQueueRingRefusal)
  case completion(GpuKMetalQueueRingRefusal)
}

/// The result of publishing the memory lifetime of one user-mode queue lane.
public enum GpuKMetalQueuePairPublication: Equatable {
  case published(GpuKMetalQueuePairLease)
  case refused(GpuKMetalQueuePairRefusal)

  public var lease: GpuKMetalQueuePairLease? {
    guard case .published(let lease) = self else { return nil }
    return lease
  }
}

/// Exact memory lifetime of the two validated rings of one published
/// user-mode queue lane. The pair proof is what makes the two directions one
/// bidirectional control channel; these references are the memory-lifetime
/// half of that same composition. They may be references of two distinct
/// charged allocations when the trusted ring proofs are distinct, or two
/// independent references of one allocation when both rings came from
/// disjoint subranges of its payload. Neither reference substitutes for the
/// other, even then.
public struct GpuKMetalQueuePairLease: Equatable {
  public let submission: GpuKMetalQueueRingLease
  public let completion: GpuKMetalQueueRingLease

  internal init(
    submission: GpuKMetalQueueRingLease, completion: GpuKMetalQueueRingLease
  ) {
    self.submission = submission
    self.completion = completion
  }
}

extension GpuKMetalMemoryComposition {
  /// Publish the memory lifetime of one user-mode queue ring whose exact
  /// backing composition `GpuUserQueue` already validated. The ring memory
  /// and the charge must be one composition (Tarwin.md section 22.8 rule 5):
  /// the admission ticket must resolve to a live, non-retiring allocation,
  /// the ring's process and slot epoch must be the admission's charged
  /// process and epoch, the ring's device the backing's device, and the
  /// ring backing must be the admission's exact backing. For a
  /// driver-managed system-memory ring that is the same Memory/DmaBuffer/
  /// IOMMU binding byte for byte. For device-local memory it is the same
  /// registered CPU-visible aperture object. For shared-virtual memory it is
  /// the process mapping of the exact Memory object and byte payload the
  /// admission's system composition proves; the GPU address itself belongs
  /// to the process space rather than to the DMA binding and therefore is
  /// not restated here.
  ///
  /// Publication takes exactly one external use of the charged allocation —
  /// a DMA-translation reference for driver-managed system memory, an
  /// execution reference for device-local memory, or a GPU-translation
  /// reference for shared-virtual memory — so process-charge retirement
  /// cannot complete while the ring may still translate (section 22.7 rule
  /// 2). A refusal publishes nothing. When the two rings of one lane publish
  /// in sequence and the second is refused, the first ring's lease is ended
  /// before the lane is abandoned; neither ring is visible to the device
  /// until both are published, so no partial memory lifetime can be
  /// observed. `publishQueuePairMemory` performs that serialized pair
  /// composition directly.
  public static func publishQueueRingMemory(
    admission: GpuKMetalMemoryAllocationAdmission,
    ring: GpuUserQueueBinding,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalQueueRingPublication {
    guard let description = accountant.resolve(admission.ticket), !description.retiring
    else { return .refused(.memoryLifetime) }
    guard ring.process == admission.charge.process,
      ring.slotEpoch == admission.charge.epoch,
      ring.device == admission.backing.device
    else { return .refused(.wrongComposition) }
    let kind: KMetalMemoryUseKind
    switch (ring.memory, admission.backing) {
    case (.system(let ringBacking), .system(let proof)):
      guard ringBacking == proof.binding else { return .refused(.wrongComposition) }
      kind = .dmaTranslation
    case (.deviceLocal(let base, let bytes), .deviceLocal(let proof)):
      // Section 22.8 rule 5: a device-local ring is registered CPU-visible
      // device-local memory, never a device-only aperture object.
      guard proof.cpuVisible, proof.allocation == ring.allocation, proof.base == base,
        proof.bytes == bytes
      else { return .refused(.wrongComposition) }
      kind = .execution
    case (
      .processMapping(let ringMemory, _, let ringBytes), .system(let proof)
    ):
      // Shared virtual addressing reaches the same charged system payload
      // through the process's own page tables. The ring proof was admitted
      // only after the address space resolved its whole range for the exact
      // allocation; at this boundary the allocation identity, memory object,
      // object-local payload offset and byte count must still be the
      // admission's exact system-memory composition.
      guard ring.allocation == proof.binding.allocation,
        ring.backingOffset == proof.binding.offset, ringMemory == proof.binding.memory,
        ringBytes == proof.binding.bytes
      else { return .refused(.wrongComposition) }
      kind = .gpuTranslation
    default:
      return .refused(.wrongComposition)
    }
    guard let translation = accountant.beginUse(admission.ticket, kind: kind)
    else { return .refused(.referenceCapacity) }
    return .published(
      GpuKMetalQueueRingLease(
        allocation: admission.ticket, use: ring.use, memoryUse: kind,
        translation: translation))
  }

  /// Publish the memory lifetime of both rings of one validated user-mode
  /// queue lane. `pair` is the kernel queue proof that already established
  /// the directions, context, process, device, slot epoch, operation
  /// authority and backing disjointness; the two admissions are the memory
  /// ledger proofs of the allocations those rings independently validated.
  /// They may be the same admission value when both rings are disjoint
  /// subranges of one charged allocation. The composition publishes no ring
  /// unless both references are admitted: a completion-side refusal consumes
  /// the just-published submission lease before returning, so teardown never
  /// has to infer or roll back a lane the device was never allowed to see.
  public static func publishQueuePairMemory(
    submissionAdmission: GpuKMetalMemoryAllocationAdmission,
    completionAdmission: GpuKMetalMemoryAllocationAdmission,
    pair: GpuUserQueuePair,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalQueuePairPublication {
    switch publishQueueRingMemory(
      admission: submissionAdmission, ring: pair.submission, accountant: &accountant)
    {
    case .refused(let refusal):
      return .refused(.submission(refusal))
    case .published(let submission):
      switch publishQueueRingMemory(
        admission: completionAdmission, ring: pair.completion, accountant: &accountant)
      {
      case .refused(let refusal):
        _ = endQueueRingLease(submission, accountant: &accountant)
        return .refused(.completion(refusal))
      case .published(let completion):
        return .published(
          GpuKMetalQueuePairLease(submission: submission, completion: completion))
      }
    }
  }

  /// End the memory lifetime of one queue ring after queue teardown. The
  /// caller's prior proof is the teardown ordering of Tarwin.md section 22.8
  /// rule 7: doorbells, interrupts and device consumption stopped, GPU and
  /// CPU access drained, mappings invalidated and, for a shared-virtual
  /// ring, the PASID-space invalidation ordering completed. The ticket is
  /// validated against its allocation and the exact memory-use kind this
  /// lease published before it is consumed, so a stale, wrong-kind or
  /// foreign ticket ends nothing. False when the lease named no live
  /// translation of its allocation.
  public static func endQueueRingLease(
    _ lease: GpuKMetalQueueRingLease,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard let translation = accountant.resolveUse(lease.translation),
      translation.allocation == lease.allocation,
      translation.kind == lease.memoryUse
    else { return false }
    return accountant.endUse(lease.translation)
  }

  /// End both ring references of one queue lane after the lane teardown
  /// ordering of Tarwin.md section 22.8 rule 7 has completed. Both tickets
  /// are resolved and checked against their allocation, direction and exact
  /// memory-use kind before either is consumed; because the owner serializes
  /// the accountant, that validation makes the two consumes one exact
  /// teardown boundary. False consumes nothing when either lease is stale,
  /// wrong-kind or foreign.
  public static func endQueuePairLease(
    _ lease: GpuKMetalQueuePairLease,
    accountant: inout KMetalMemoryAccountant
  ) -> Bool {
    guard lease.submission.use == .submission, lease.completion.use == .completion,
      let submission = accountant.resolveUse(lease.submission.translation),
      submission.allocation == lease.submission.allocation,
      submission.kind == lease.submission.memoryUse,
      let completion = accountant.resolveUse(lease.completion.translation),
      completion.allocation == lease.completion.allocation,
      completion.kind == lease.completion.memoryUse
    else { return false }
    let submissionEnded = accountant.endUse(lease.submission.translation)
    let completionEnded = accountant.endUse(lease.completion.translation)
    return submissionEnded && completionEnded
  }
}
