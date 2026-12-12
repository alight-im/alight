/// Intel TDX virtual-processor entry operands and KeyID reuse ordering
/// evidence (Tarwin §§5.1, 13.1 and 23.6).
///
/// A finalized trust domain becomes execution when its virtual processors
/// enter through TDH.VP.ENTER, and its key becomes safe to vend again only
/// after the architectural teardown sequence proves that translations and
/// ciphertext lines of the old domain can no longer affect new memory. Both
/// are architectural orderings with exact operand shapes. This surface carries
/// operand validation, register-image publication and scalar ordering evidence
/// only: interruptibility policy, run-time exit handling, writeback resume
/// serialization and the allocator's free-list discipline remain composition
/// obligations.

/// Input operand for an initial TDH.VP.ENTER, or an entry following an
/// asynchronous TD exit with no host-recoverability, resume-L1 or posted-
/// interrupt notification flags. RCX bits 51...12 are the data-physical
/// TDVPR page field and bits 11...0 plus 63...52 are architectural zero;
/// because the page address is aligned, the validated value is exactly the
/// TDVPR data-physical address. Entry following a synchronous
/// TDCALL(TDG.VP.VMCALL) has a wider register contract and is not represented
/// by this type. The operand itself proves nothing about readiness —
/// readiness is the composition's pairing of the per-VCPU ordering evidence
/// with the owning domain's finalized phase.
public struct X64TDXVPEnterOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(tdvprPhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry)
    else { return nil }
    rcx = tdvprPhysical
  }
}

/// Publish initial-entry TDH.VP.ENTER input as one complete six-cell
/// register image. RCX is the validated root-page operand and every other
/// input cell is architectural zero for this entry form: entry parameters
/// live in the control structures, not in the common registers.
// Invariant: The six-cell clear succeeded before the indexed RCX write, so
// that write is inside initialized caller-pinned register storage.
@_semantics("tarwin.context.any")
public func x64TDXWriteVPEnterRegisterImage(
  _ operands: X64TDXVPEnterOperands,
  into registers: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard unsafe x64TDXClearHostSEAMCallRegisters(registers) else { return false }
  unsafe registers[X64TDXHostSEAMCallRegisterIndex.rcx] = operands.rcx
  return true
}

/// Architectural state of one guest KeyID's reuse safety. KeyID zero and the
/// module global key never pass through this machine; only the firmware
/// partition's guest keys have a vend/reuse lifecycle. The order is not
/// policy: virtual processors must be flushed before cache writeback is
/// meaningful, writeback (or the module's architectural skip evidence) must
/// precede TDH.MNG.KEY.FREEID, and only that successful free makes the key
/// available for a later domain.
public enum X64TDXKeyReusePhase: UInt8, Equatable, Sendable {
  /// The allocator has vended the key to one trust domain. TDH.MNG.KEY.CONFIG
  /// and private-memory use are meaningful in this phase only.
  case vended
  /// TDH.MNG.VPFLUSHDONE succeeded for the domain after every associated
  /// virtual processor was flushed. Cache writeback is the next architectural
  /// step unless the module enumerates it as unnecessary.
  case virtualProcessorsFlushed
  /// The cache and memory-controller writeback sequence has completion
  /// evidence. The key is still bound until TDH.MNG.KEY.FREEID succeeds.
  case writebackComplete
  /// TDH.MNG.KEY.FREEID succeeded. The key may be vended again; reclamation
  /// of the old domain's pages is tracked by the trust-domain lifecycle and
  /// the memory allocator, not by this key-ordering value.
  case freed
}

/// Exact scalar ordering evidence for the reuse safety of one guest KeyID.
/// The composition owns the per-LP TDH.VP.FLUSH calls, TDH.MNG.VPFLUSHDONE,
/// the writeback SEAMCALLs, their resumable completion tracking and the
/// allocator discipline; this value records only the architectural ordering.
/// Vending a key in any state but the documented initial acquisition is never
/// meaningful here: reuse is the transition this evidence exists to gate, and
/// the allocator consults `reusePermitted` exactly once per reuse decision
/// under its own serialization.
public struct X64TDXKeyReuseEvidence: Equatable, Sendable {
  public private(set) var phase: X64TDXKeyReusePhase
  /// Whether this machine requires TDH.PHYMEM.CACHE.WB before the key may be
  /// freed. This is fixed module-enumerated machine evidence, not a per-key
  /// policy choice.
  public let cacheWritebackRequired: Bool

  /// Begin evidence at the moment one guest KeyID is vended to a trust
  /// domain. Keys inside the firmware TDX guest partition are the only ones
  /// with a reuse lifecycle; passing the global key or an out-of-partition
  /// value is malformed evidence rather than a lifecycle.
  @_semantics("tarwin.context.any")
  public init?(
    keyID: UInt32,
    partition: X64IntelKeyIDPartition,
    cacheWritebackRequired: Bool = true
  ) {
    guard let guests = partition.tdxGuestKeyIDs, guests.contains(keyID)
    else { return nil }
    phase = .vended
    self.cacheWritebackRequired = cacheWritebackRequired
  }

  /// TDH.MNG.VPFLUSHDONE is meaningful only while the key is still bound to
  /// its old domain. Repeating the domain-wide proof is not lifecycle
  /// progress.
  @_semantics("tarwin.context.any")
  public var virtualProcessorFlushDonePermitted: Bool { phase == .vended }

  /// Writeback completion evidence is meaningful only after all virtual
  /// processors have been flushed and only on a machine whose module
  /// enumeration requires the writeback. Recording the architectural skip is
  /// not completion evidence and does not pass through this transition.
  @_semantics("tarwin.context.any")
  public var writebackCompletionPermitted: Bool {
    phase == .virtualProcessorsFlushed && cacheWritebackRequired
  }

  /// TDH.MNG.KEY.FREEID is meaningful after writeback completion, or after
  /// the flush proof on a machine whose module enumerates the writeback as
  /// architecturally unnecessary. It is never meaningful before the flush
  /// proof, even when writeback is skipped.
  @_semantics("tarwin.context.any")
  public var keyFreePermitted: Bool {
    phase == .writebackComplete
      || (!cacheWritebackRequired && phase == .virtualProcessorsFlushed)
  }

  /// The allocator may vend this key to a new domain only after successful
  /// TDH.MNG.KEY.FREEID in the exact order above.
  @_semantics("tarwin.context.any")
  public var reusePermitted: Bool { phase == .freed }

  /// Record successful TDH.MNG.VPFLUSHDONE after the composition's exact
  /// per-VCPU flush evidence. False means the operation was out of phase and
  /// no state changed.
  @_semantics("tarwin.context.any")
  public mutating func recordVirtualProcessorFlushDoneSuccess() -> Bool {
    guard virtualProcessorFlushDonePermitted else { return false }
    phase = .virtualProcessorsFlushed
    return true
  }

  /// Record completion evidence of the required memory-hierarchy writeback.
  /// The composition supplies the completeness proof — terminal success of
  /// the resumable operation on every required WBINVD domain — because this
  /// scalar value cannot enumerate cachelines. False means the key was not
  /// in its post-flush phase or the machine architecturally skips writeback.
  @_semantics("tarwin.context.any")
  public mutating func recordWritebackCompletion() -> Bool {
    guard writebackCompletionPermitted else { return false }
    phase = .writebackComplete
    return true
  }

  /// Record successful TDH.MNG.KEY.FREEID. False means the architectural
  /// flush/writeback ordering was incomplete or the free was repeated.
  @_semantics("tarwin.context.any")
  public mutating func recordKeyFreeSuccess() -> Bool {
    guard keyFreePermitted else { return false }
    phase = .freed
    return true
  }
}
