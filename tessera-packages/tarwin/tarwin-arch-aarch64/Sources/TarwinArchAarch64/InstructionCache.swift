/// A byte range whose written instructions must become executable on aarch64.
///
/// Swift does not expose the cache operations needed between writing A64
/// instructions and executing them. The architecture package therefore makes
/// the range explicit: arithmetic overflow and an empty range are refused on
/// every host, while mapping lifetime, write permission, mutual exclusion and
/// publication to other processors remain composition responsibilities.
public struct ArmInstructionCacheRange: Equatable, Sendable {
  /// First byte written with instructions. It need not be cache-line aligned:
  /// the architectural operation starts with the line containing this byte.
  public let base: UInt64
  /// Exact byte count written. Zero is not a synchronization operation.
  public let byteCount: UInt64

  /// Nil for an empty range or one whose last byte is not representable.
  @_semantics("tarwin.context.any")
  public init?(base: UInt64, byteCount: UInt64) {
    guard byteCount != 0 else { return nil }
    let (_, overflow) = base.addingReportingOverflow(byteCount - 1)
    guard !overflow else { return nil }
    self.base = base
    self.byteCount = byteCount
  }

  /// The number of cache-maintenance operations needed for a nonzero
  /// power-of-two line stride. Counting from the aligned first line matters:
  /// an unaligned two-byte range that crosses a line boundary touches two
  /// instruction-cache lines even though its byte count fits in one.
  @_semantics("tarwin.context.any")
  public func maintenanceLineCount(stride: UInt64) -> UInt64? {
    guard stride != 0, stride & (stride - 1) == 0 else { return nil }
    let alignedBase = base & ~(stride - 1)
    let last = base + byteCount - 1
    return (last - alignedBase) / stride + 1
  }
}

/// Whether the arguments form a representable nonempty instruction range.
/// Kept as a function because the assembly entry point has no failure result:
/// validated callers call it only after this predicate accepts the range.
@_semantics("tarwin.context.any")
public func armInstructionCacheRangeValid(base: UInt64, byteCount: UInt64) -> Bool {
  ArmInstructionCacheRange(base: base, byteCount: byteCount) != nil
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_instruction_cache_sync") private func instructionCacheSynchronize(
    _ base: UInt64, _ byteCount: UInt64
  )

  /// Clean written data to the point of unification, invalidate the matching
  /// instruction-cache lines and complete the architectural synchronization
  /// sequence before returning. This is local cache maintenance for exact
  /// instruction bytes already written; it does not publish a mapping, stop
  /// other processors, replace a break instruction atomically, or perform the
  /// cross-processor firmware/debug handshake a composition may require.
  ///
  /// False means the byte range was empty or arithmetic-overflowing and no
  /// cache operation ran. True means the complete local sequence finished.
  @_semantics("tarwin.context.any")
  public func armSynchronizeInstructionCache(base: UInt64, byteCount: UInt64) -> Bool {
    guard armInstructionCacheRangeValid(base: base, byteCount: byteCount) else { return false }
    instructionCacheSynchronize(base, byteCount)
    return true
  }
#endif
