/// Intel TDX virtual-processor entry operands and KeyID reuse ordering
/// evidence (Tarwin §§5.1, 13.1 and 23.6).
///
/// A finalized trust domain becomes execution when its virtual processors
/// enter through TDH.VP.ENTER, and its key becomes safe to vend again only
/// when every cacheline ever written under it can no longer decrypt new
/// memory. Both are architectural orderings with exact operand shapes. This
/// surface carries operand validation, register-image publication and scalar
/// ordering evidence only: interruptibility policy, run-time exit handling,
/// writeback resume serialization and the allocator's free-list discipline
/// remain composition obligations.

/// Input operand for TDH.VP.ENTER. RCX is the data-physical address of the
/// virtual processor's root control page. Entry is the one host operation
/// that consumes a finalized domain's CPU time; the operand itself proves
/// nothing about readiness — readiness is the composition's pairing of the
/// per-VCPU ordering evidence with the owning domain's finalized phase.
public struct X64TDXVPEnterOperands: Equatable, Sendable {
  public let rcx: UInt64

  @_semantics("tarwin.context.any")
  public init?(tdvprPhysical: UInt64, geometry: X64IntelMemoryEncryptionGeometry) {
    guard x64TDXDataPhysicalPageOperand(tdvprPhysical, geometry: geometry)
    else { return nil }
    rcx = tdvprPhysical
  }
}

/// Publish TDH.VP.ENTER input as one complete six-cell register image. RCX
/// is the validated root-page operand and every other input cell is
/// architectural zero: entry parameters live in the control structures, not
/// in the common registers.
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
/// policy: a key whose old ciphertext lines may still sit in caches or
/// memory-controller state must never encrypt a new domain's memory, because
/// stale lines would decrypt as the new domain's private contents.
public enum X64TDXKeyReusePhase: UInt8, Equatable, Sendable {
  /// The allocator has vended the key to one trust domain. TDH.MNG.KEY.CONFIG
  /// and private-memory use are meaningful in this phase only.
  case vended
  /// TDH.MNG.KEY.FREEID succeeded after the domain's complete reclamation.
  /// No new memory operation may use the key, but old ciphertext lines may
  /// still exist in the memory hierarchy.
  case freed
  /// The cache and memory-controller writeback of every line ever encrypted
  /// under the key has completion evidence. Only now is the key reusable.
  case writebackComplete
}

/// Exact scalar ordering evidence for the reuse safety of one guest KeyID.
/// The composition owns the writeback SEAMCALLs, their resumable completion
/// tracking and the allocator discipline; this value records only the
/// architectural ordering. Vending a key in any state but the documented
/// initial acquisition is never meaningful here: reuse is the transition
/// this evidence exists to gate, and the allocator consults `reusePermitted`
/// exactly once per reuse decision under its own serialization.
public struct X64TDXKeyReuseEvidence: Equatable, Sendable {
  public private(set) var phase: X64TDXKeyReusePhase

  /// Begin evidence at the moment one guest KeyID is vended to a trust
  /// domain. Keys inside the firmware TDX guest partition are the only ones
  /// with a reuse lifecycle; passing the global key or an out-of-partition
  /// value is malformed evidence rather than a lifecycle.
  @_semantics("tarwin.context.any")
  public init?(keyID: UInt32, partition: X64IntelKeyIDPartition) {
    guard let guests = partition.tdxGuestKeyIDs, guests.contains(keyID)
    else { return nil }
    phase = .vended
  }

  /// TDH.MNG.KEY.FREEID is meaningful only for a key still bound to its
  /// domain. Repeating the free or writebacking a key whose domain never
  /// released it is not lifecycle progress.
  @_semantics("tarwin.context.any")
  public var keyFreePermitted: Bool { phase == .vended }

  /// Writeback completion evidence is meaningful only after the key has been
  /// freed: writing back lines of a key still encrypting a live domain's
  /// memory is not a reuse transition.
  @_semantics("tarwin.context.any")
  public var writebackCompletionPermitted: Bool { phase == .freed }

  /// The allocator may vend this key to a new domain only after both the
  /// free and the complete writeback, in that order.
  @_semantics("tarwin.context.any")
  public var reusePermitted: Bool { phase == .writebackComplete }

  /// Record successful TDH.MNG.KEY.FREEID for the key's one domain. False
  /// means the operation was out of phase and no state changed.
  @_semantics("tarwin.context.any")
  public mutating func recordKeyFreeSuccess() -> Bool {
    guard keyFreePermitted else { return false }
    phase = .freed
    return true
  }

  /// Record completion evidence of the key's full memory-hierarchy
  /// writeback. The composition supplies the completeness proof — the
  /// resumable writeback operation's terminal status — because this scalar
  /// value cannot enumerate cachelines. False means the key was not in its
  /// freed phase.
  @_semantics("tarwin.context.any")
  public mutating func recordWritebackCompletion() -> Bool {
    guard writebackCompletionPermitted else { return false }
    phase = .writebackComplete
    return true
  }
}
