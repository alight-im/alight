/// x64 64-byte direct-store evidence and operands (Tarwin §§5.1 and 13).
///
/// MOVDIR64B reads 64 bytes from a normal source memory operand and performs
/// one direct store of those bytes to a 64-byte-aligned destination using the
/// architectural write-combining protocol. The 64-byte destination write is
/// atomic; the source read is not. Direct stores are weakly ordered and are
/// never ordinary cache-coherent stores, so ownership, translation, source
/// lifetime, KeyID/encryption meaning and the required fence boundary remain
/// composition proofs. This surface supplies exact feature gating and operand
/// validation only; it never invents those proofs.

/// Validated operands of one MOVDIR64B instruction. The destination is the
/// linear offset consumed through ES by the register operand and must be
/// 64-byte aligned. The architecture enforces no alignment restriction on the
/// 64-byte source memory operand, so this type does not invent one.
public struct X64DirectStore64BOperands: Equatable, Sendable {
  public let destination: UInt64
  public let source: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    destination: UInt64,
    source: UInt64,
    evidence: X64OptionalMachineFeatureEvidence
  ) {
    guard evidence.movdir64b, destination & 63 == 0 else { return nil }
    self.destination = destination
    self.source = source
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_movdir64b") private func directStore64B(
    _ destination: UInt64, _ source: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_directstore_sfence") private func directStoreSFence()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_directstore_mfence") private func directStoreMFence()

  /// Execute exactly one MOVDIR64B with validated operands. The instruction
  /// first performs its source load and then its 64-byte direct-store write;
  /// neither this call nor the instruction itself creates translation,
  /// lifetime, encryption or ordering evidence. In particular, no fence is
  /// silently attached: weakly ordered completion must be published through
  /// the exact fence operation the memory transition requires.
  // Invariant: operand construction proved CPUID.7.0:ECX[28] and destination
  // alignment. The assembly entry performs the one architectural instruction
  // with those two addresses and touches no additional memory operand.
  @_semantics("tarwin.context.any")
  public func x64DirectStore64B(_ operands: X64DirectStore64BOperands) {
    directStore64B(operands.destination, operands.source)
  }

  /// Execute SFENCE as the store-ordering completion boundary for direct
  /// stores. This is the exact fence when the transition requires their
  /// writes to be ordered before later stores or store-based publication.
  // Invariant: the assembly entry is exactly SFENCE and names no memory.
  @_semantics("tarwin.context.any")
  public func x64DirectStore64BStoreFence() {
    directStoreSFence()
  }

  /// Execute MFENCE as the full memory-ordering completion boundary for
  /// direct stores. Destructive memory conversions whose later proof includes
  /// load/store ordering use this stronger architectural boundary rather than
  /// treating the direct-store instruction itself as ordered completion.
  // Invariant: the assembly entry is exactly MFENCE and names no memory.
  @_semantics("tarwin.context.any")
  public func x64DirectStore64BMemoryFence() {
    directStoreMFence()
  }
#endif
