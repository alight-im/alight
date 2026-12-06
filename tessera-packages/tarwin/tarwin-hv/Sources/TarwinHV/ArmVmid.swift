import KCore

// ARMv8-A VTTBR_EL2.VMID lifetime. A VMID names a virtual machine's stage-two
// translation context on every CPU. Reuse is safe only when the CPU that is
// about to install a recycled identifier first drops every VMID-tagged
// translation it may hold, and when identifiers currently installed on other
// CPUs are never reissued underneath their running VMs.
//
// Tarwin already solves exactly that general problem in kcore's
// ContextIDGenerations: identifiers are handed out in generations, an active
// identifier is reserved across a generation transition, and every CPU owes
// one local flush before installing in the new generation. This file is the
// aarch64 hypervisor's typed use of that allocator. VMID zero remains the
// no-assignment sentinel; identifier one is the first guest VMID.

/// One VMID installation decision for the CPU performing a vCPU entry.
public struct ArmVmidAssignment: Equatable, Sendable {
  /// Non-zero VMID below the allocator's architectural evidence limit.
  public let vmid: UInt16
  /// Allocator generation owning the lease.
  public let generation: UInt64
  /// True when this CPU must invalidate all cached guest translations before
  /// installing the VMID. The machine owner performs the exact TLBI form its
  /// hardware requires; the allocator has already proven that this local
  /// invalidation is sufficient for identifier reuse.
  public let flushLocal: Bool
}

/// One virtual machine's VMID lease. The lease is shared by all vCPUs of the
/// machine: migration does not by itself change the VMID, because cached
/// translations under a live generation still denote the same stage-two
/// context. It is non-copyable so two machine objects cannot independently
/// believe they own the same translation-context identity.
public struct ArmVmidLease: ~Copyable {
  let context = KernelContextID()

  public init() {}

  /// The last assigned VMID and generation, or nil before the first entry.
  /// The value is authoritative only when compared with the allocator's
  /// current generation through a fresh `assign`; a stored numeric VMID must
  /// never be installed directly after a generation transition.
  public borrowing func assigned() -> (vmid: UInt16, generation: UInt64)? {
    guard let assigned = context.assigned() else { return nil }
    return (vmid: assigned.identifier, generation: assigned.generation)
  }
}

/// Machine-wide allocator for aarch64 VMIDs.
///
/// Initialize with `wideVMIDs` only when uniform hardware evidence admits the
/// 16-bit VMID form; otherwise the allocator uses the 8-bit architectural
/// space. Zero is excluded through `firstIdentifier = 1`. The kcore allocator
/// requires more usable identifiers than physical CPUs because a generation
/// transition may reserve one active VMID per CPU. A machine that cannot meet
/// that proof does not receive a weaker allocator here: composing one would
/// require stopping every old-generation VM at wrap and is a platform policy
/// decision outside this fast path.
public struct ArmVmidAllocator: ~Copyable {
  private let generations: ContextIDGenerations

  /// Words of bitmap storage needed for the selected VMID width.
  public static func bitmapWords(wideVMIDs: Bool) -> Int {
    ContextIDGenerations.bitmapWords(capacity: wideVMIDs ? 65_536 : 256)
  }

  /// `bits` and `processors` are pinned allocator-owned storage as documented
  /// by `ContextIDGenerations`. The processor count is the machine's count of
  /// CPUs on which any vCPU may enter, not the number of vCPUs in one VM.
  @unsafe public init?(
    bits: UnsafeMutableBufferPointer<UInt64>,
    processors: UnsafeMutablePointer<ContextIDProcessorState>, processorCount: Int,
    wideVMIDs: Bool
  ) {
    guard
      let generations = ContextIDGenerations(
        bits: bits, processors: processors, processorCount: processorCount,
        capacity: wideVMIDs ? 65_536 : 256, firstIdentifier: 1)
    else { return nil }
    self.generations = generations
  }

  /// The generation VMIDs are being issued in. It only grows.
  public borrowing func currentGeneration() -> UInt64 { generations.currentGeneration() }

  /// Assign `lease` for entry on `cpu`. The caller is that CPU and holds the
  /// same interrupt/entry serialization required by `ContextIDGenerations`;
  /// when `flushLocal` is true it performs the machine-wide generation's local
  /// VMID invalidation before loading VTTBR_EL2. The result may be the same
  /// numeric VMID as before, a retained running VMID in a new generation, or
  /// a fresh identifier. No callback can fail after this point: generation
  /// validity and local flushing are the complete reuse proof.
  public borrowing func assign(
    _ lease: borrowing ArmVmidLease, cpu: Int, pause: () -> Void
  ) -> ArmVmidAssignment {
    let assignment = generations.assign(lease.context, cpu: cpu, pause: pause)
    return ArmVmidAssignment(
      vmid: assignment.identifier, generation: assignment.generation,
      flushLocal: assignment.flushLocal)
  }

  /// Record that this CPU has dropped every cached VMID-tagged translation
  /// for reasons of its own, satisfying a flush the allocator still owed it.
  public borrowing func localFlushDone(cpu: Int) {
    generations.localFlushDone(cpu: cpu)
  }
}
