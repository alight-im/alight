import KCore

// RISC-V hgatp.VMID lifetime. A VMID names one virtual machine's G-stage
// translation context on every hart. Reuse is safe only when the hart that is
// about to install a recycled identifier first drops every VMID-tagged
// translation it may hold, and when identifiers currently installed on other
// harts are never reissued underneath their running VMs.
//
// This is the rv64 hypervisor's typed use of kcore's generation allocator,
// the same correctness mechanism used for aarch64 VMIDs. VMID zero remains
// the no-assignment sentinel; identifier one is the first guest VMID.

/// One rv64 VMID installation decision for the hart performing a vCPU entry.
public struct RVVmidAssignment: Equatable, Sendable {
  /// Non-zero VMID below the allocator's uniform hardware-width limit.
  public let vmid: UInt16
  /// Allocator generation owning the lease.
  public let generation: UInt64
  /// True when this hart must invalidate all cached G-stage translations
  /// before installing the VMID. The machine owner performs HFENCE.GVMA with
  /// the required barrier ordering; the allocator has already proven that
  /// this local invalidation is sufficient for identifier reuse.
  public let flushLocal: Bool
}

/// One virtual machine's rv64 VMID lease. The lease is shared by all vCPUs of
/// the machine: migration does not by itself change the VMID, because cached
/// translations under a live generation still denote the same G-stage context.
/// It is non-copyable so two machine objects cannot independently believe they
/// own the same translation-context identity.
public struct RVVmidLease: ~Copyable {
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

/// Machine-wide allocator for rv64 hypervisor VMIDs.
///
/// `vmidBits` is the uniform implemented hgatp.VMID width intersected across
/// every hart, one through fourteen. Zero-width hardware cannot use this
/// allocator and cannot offer VMID-isolated guests through the dynamic entry
/// path. Zero is excluded through `firstIdentifier = 1`. The kcore allocator
/// requires more usable identifiers than physical harts because a generation
/// transition may reserve one active VMID per hart. A machine that cannot
/// meet that proof does not receive a weaker allocator here: composing one
/// would require stopping every old-generation VM at wrap and is a platform
/// policy decision outside this fast path.
public struct RVVmidAllocator: ~Copyable {
  private let generations: ContextIDGenerations

  /// The identifier capacity of an implemented VMID width, including the
  /// reserved zero identifier.
  public static func capacity(vmidBits: UInt8) -> Int? {
    guard vmidBits >= 1 && vmidBits <= 14 else { return nil }
    return 1 << Int(vmidBits)
  }

  /// Words of bitmap storage needed for the uniform VMID width.
  public static func bitmapWords(vmidBits: UInt8) -> Int? {
    guard let capacity = capacity(vmidBits: vmidBits) else { return nil }
    return ContextIDGenerations.bitmapWords(capacity: capacity)
  }

  /// Compose one machine VMID width from the implemented width discovered on
  /// every hart that may enter a vCPU. Because the VMID field is contiguous
  /// and zero-origin in hgatp, the machine's safe width is the minimum of the
  /// per-hart widths, not the width of the hart that happened to boot first.
  /// An empty machine, an invalid zero width and a width above the
  /// architectural field all fail closed; silently clamping any of them would
  /// let the machine publish evidence hardware never supplied.
  public static func machineWidth<S: Sequence>(widths: S) -> UInt8? where S.Element == UInt8 {
    var result: UInt8?
    for width in widths {
      guard capacity(vmidBits: width) != nil else { return nil }
      result = min(result ?? width, width)
    }
    return result
  }

  /// The width a machine may use after both hardware-width evidence and the
  /// allocator's generation-reservation proof are considered. `hartCount` is
  /// the count of harts on which any vCPU may enter. The reserved zero VMID
  /// makes the usable count `2^width - 1`; kcore requires that count to be
  /// strictly greater than the hart count so generation wrap can retain one
  /// active context per hart and still issue a fresh identifier.
  public static func admittedWidth<S: Sequence>(widths: S, hartCount: Int) -> UInt8?
  where S.Element == UInt8 {
    guard hartCount > 0, let width = machineWidth(widths: widths),
      let capacity = capacity(vmidBits: width), capacity - 1 > hartCount
    else { return nil }
    return width
  }

  /// `bits` and `processors` are pinned allocator-owned storage as documented
  /// by `ContextIDGenerations`. The processor count is the machine's count of
  /// harts on which any vCPU may enter, not the number of vCPUs in one VM.
  @unsafe public init?(
    bits: UnsafeMutableBufferPointer<UInt64>,
    processors: UnsafeMutablePointer<ContextIDProcessorState>, processorCount: Int,
    vmidBits: UInt8
  ) {
    guard
      let capacity = Self.capacity(vmidBits: vmidBits),
      let generations = ContextIDGenerations(
        bits: bits, processors: processors, processorCount: processorCount,
        capacity: capacity, firstIdentifier: 1)
    else { return nil }
    self.generations = generations
  }

  /// The generation VMIDs are being issued in. It only grows.
  public borrowing func currentGeneration() -> UInt64 { generations.currentGeneration() }

  /// Assign `lease` for entry on `cpu`. The caller is that hart and holds the
  /// same interrupt/entry serialization required by `ContextIDGenerations`;
  /// when `flushLocal` is true it performs HFENCE.GVMA before loading hgatp.
  /// The result may be the same numeric VMID as before, a retained running
  /// VMID in a new generation, or a fresh identifier. No callback can fail
  /// after this point: generation validity and local flushing are the
  /// complete reuse proof.
  public borrowing func assign(
    _ lease: borrowing RVVmidLease, cpu: Int, pause: () -> Void
  ) -> RVVmidAssignment {
    let assignment = generations.assign(lease.context, cpu: cpu, pause: pause)
    return RVVmidAssignment(
      vmid: assignment.identifier, generation: assignment.generation,
      flushLocal: assignment.flushLocal)
  }

  /// Record that this hart has dropped every cached G-stage translation for
  /// reasons of its own, satisfying a flush the allocator still owed it.
  public borrowing func localFlushDone(cpu: Int) {
    generations.localFlushDone(cpu: cpu)
  }
}
