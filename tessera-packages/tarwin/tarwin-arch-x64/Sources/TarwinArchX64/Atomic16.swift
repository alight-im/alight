/// Whether an address can perform one sixteen-byte atomic kernel-memory
/// publication. The x64 primitive is CMPXCHG16B, whose memory operand must
/// be naturally aligned. Tarwin's structure-memory objects are kernel
/// memory, so the canonical upper-half rule is the same one the scalar MMIO
/// surface uses; translating a physical structure address into that memory
/// remains the memory composition's responsibility.
@_semantics("tarwin.context.any")
public func x64Atomic16AccessValid(_ address: UInt64, la57: Bool) -> Bool {
  x64CanonicalKernelAddress(address, la57: la57) && address & 15 == 0
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_atomic_store16") private func atomicStore16(
    _ address: UInt64, _ low: UInt64, _ high: UInt64)

  /// Publish both little-endian words of one aligned sixteen-byte memory
  /// entry as a single architectural store. A true result means the locked
  /// CMPXCHG16B completed as one atomic sixteen-byte update; hardware reading
  /// the entry through its architected sixteen-byte access never observes one
  /// old word beside one new word. The caller owns the memory for the
  /// publication's lifetime and serializes software writers; hardware readers
  /// may still hold a cached copy, whose invalidation is the owning structure's
  /// contract rather than part of this memory primitive.
  @_semantics("tarwin.context.any")
  public func x64AtomicStore16(
    address: UInt64, low: UInt64, high: UInt64, la57: Bool
  ) -> Bool {
    guard x64Atomic16AccessValid(address, la57: la57) else { return false }
    atomicStore16(address, low, high)
    return true
  }
#endif
