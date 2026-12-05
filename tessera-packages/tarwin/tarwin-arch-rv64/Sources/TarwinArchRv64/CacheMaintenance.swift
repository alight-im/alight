/// Cache-block maintenance operations of Zicbom. rv64.base also requires
/// Zic64b, so every operation names one 64-byte cache block; the port does
/// not discover or guess a second stride.
public enum RvCacheMaintenanceOperation: UInt8, Equatable, Sendable {
  /// Write back every dirty line the byte span touches, keeping it valid.
  case clean = 0
  /// Write back and then invalidate every line the byte span touches.
  case flush = 1
  /// Invalidate without a writeback. Dirty bytes in a touched block are
  /// destroyed, so this operation is admitted only for a whole-block span.
  case invalidate = 2
}

public enum RvCacheBlockMaintenance {
  /// The one cache-block size the Zic64b part of rv64.base fixes.
  public static let blockBytes: UInt64 = 64

  /// The number of cache blocks a nonempty byte span touches. The span need
  /// not begin or end on a block boundary: the operation necessarily covers
  /// the complete first and last blocks. Nil for an empty or overflowing span.
  @_semantics("tarwin.context.any")
  public static func touchedBlockCount(base: UInt64, byteCount: UInt64) -> UInt64? {
    guard byteCount != 0 else { return nil }
    let (last, overflow) = base.addingReportingOverflow(byteCount - 1)
    guard !overflow else { return nil }
    let first = base & ~(blockBytes - 1)
    return (last - first) / blockBytes + 1
  }

  /// The base address of touched block `index`, or nil outside the span's
  /// touched-block count. The returned address is the exact operand a CBO
  /// instruction takes; it is aligned because the operation names a block.
  @_semantics("tarwin.context.any")
  public static func touchedBlock(base: UInt64, byteCount: UInt64, index: UInt64) -> UInt64? {
    guard let count = touchedBlockCount(base: base, byteCount: byteCount), index < count
    else { return nil }
    return (base & ~(blockBytes - 1)) + index * blockBytes
  }

  /// Whether the span is exactly whole cache blocks. Invalidate needs this
  /// ownership shape: it discards dirty data rather than writing it back, so
  /// touching bytes outside the buffer would destroy memory the operation did
  /// not own. The zero-length form is false here because it is not a cache
  /// maintenance operation.
  @_semantics("tarwin.context.any")
  public static func wholeBlockSpanValid(base: UInt64, byteCount: UInt64) -> Bool {
    byteCount != 0 && base & (blockBytes - 1) == 0 && byteCount & (blockBytes - 1) == 0
      && touchedBlockCount(base: base, byteCount: byteCount) != nil
  }

  /// Validation shared by every freestanding maintenance primitive. Clean
  /// and flush may cover an arbitrary byte span because they preserve dirty
  /// data; invalidate is restricted to the whole-block ownership shape above.
  @_semantics("tarwin.context.any")
  public static func spanValid(
    base: UInt64, byteCount: UInt64, operation: RvCacheMaintenanceOperation
  ) -> Bool {
    if operation == .invalidate {
      return wholeBlockSpanValid(base: base, byteCount: byteCount)
    }
    return touchedBlockCount(base: base, byteCount: byteCount) != nil
  }
}

/// Validate one maintenance span.
@_semantics("tarwin.context.any")
public func rvCacheMaintenanceSpanValid(
  base: UInt64, byteCount: UInt64, operation: RvCacheMaintenanceOperation
) -> Bool {
  RvCacheBlockMaintenance.spanValid(base: base, byteCount: byteCount, operation: operation)
}

/// Validate a Zicboz block-zeroing span. Unlike clean and flush, `cbo.zero`
/// writes every byte of each operand block, so partial first or last blocks
/// would overwrite memory the caller did not ask to zero. Whole-block
/// ownership is therefore mandatory even though zeroing is not a data-loss
/// invalidation.
@_semantics("tarwin.context.any")
public func rvCacheBlockZeroSpanValid(base: UInt64, byteCount: UInt64) -> Bool {
  RvCacheBlockMaintenance.wholeBlockSpanValid(base: base, byteCount: byteCount)
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_cbo_clean_blocks")
  private func cacheBlockCleanBlocks(_ firstBlock: UInt64, _ count: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_cbo_flush_blocks")
  private func cacheBlockFlushBlocks(_ firstBlock: UInt64, _ count: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_cbo_inval_blocks")
  private func cacheBlockInvalidateBlocks(_ firstBlock: UInt64, _ count: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_cbo_zero_blocks")
  private func cacheBlockZeroBlocks(_ firstBlock: UInt64, _ count: UInt64)

  /// Write back every cache block the byte span touches. The initial fence
  /// orders the CPU writes being published ahead of the maintenance loop and
  /// the final fence orders completion ahead of the device-visible write or
  /// other publication the composition performs next. True means every
  /// touched block received `cbo.clean` in ascending address order.
  @_semantics("tarwin.context.any")
  public func rv64CleanCacheBlocks(base: UInt64, byteCount: UInt64) -> Bool {
    guard rvCacheMaintenanceSpanValid(base: base, byteCount: byteCount, operation: .clean),
      let count = RvCacheBlockMaintenance.touchedBlockCount(base: base, byteCount: byteCount)
    else { return false }
    cacheBlockCleanBlocks(base & ~(RvCacheBlockMaintenance.blockBytes - 1), count)
    return true
  }

  /// Write back and invalidate every cache block the byte span touches, in
  /// ascending address order. Flush preserves dirty data even when the first
  /// or last block contains bytes outside the span; those bytes remain in
  /// memory and only their cached copies are invalidated. True means every
  /// touched block received `cbo.flush` and the completion fence retired.
  @_semantics("tarwin.context.any")
  public func rv64FlushCacheBlocks(base: UInt64, byteCount: UInt64) -> Bool {
    guard rvCacheMaintenanceSpanValid(base: base, byteCount: byteCount, operation: .flush),
      let count = RvCacheBlockMaintenance.touchedBlockCount(base: base, byteCount: byteCount)
    else { return false }
    cacheBlockFlushBlocks(base & ~(RvCacheBlockMaintenance.blockBytes - 1), count)
    return true
  }

  /// Invalidate whole cache blocks after device-visible input. This form is
  /// deliberately restricted to blocks the caller owns whole: `cbo.inval`
  /// discards dirty data without a writeback. The initial fence orders the
  /// device-completion evidence ahead of invalidation and the final fence
  /// orders invalidation ahead of the CPU reads that consume the bytes.
  @_semantics("tarwin.context.any")
  public func rv64InvalidateCacheBlocks(base: UInt64, byteCount: UInt64) -> Bool {
    guard rvCacheMaintenanceSpanValid(base: base, byteCount: byteCount, operation: .invalidate),
      let count = RvCacheBlockMaintenance.touchedBlockCount(base: base, byteCount: byteCount)
    else { return false }
    cacheBlockInvalidateBlocks(base & ~(RvCacheBlockMaintenance.blockBytes - 1), count)
    return true
  }

  /// Zero whole cache blocks with Zicboz, in ascending address order. The
  /// primitive is offered separately from `memset` because the memory
  /// routines are base-ISA code that must run before feature admission,
  /// while this operation may be selected only after the composition has
  /// admitted and enabled Zicboz. The initial fence orders prior ownership
  /// changes ahead of the writes and the final fence orders the zero writes
  /// ahead of subsequent publication. True means every requested whole block
  /// received `cbo.zero` and the completion fence retired.
  @_semantics("tarwin.context.any")
  public func rv64ZeroCacheBlocks(base: UInt64, byteCount: UInt64) -> Bool {
    guard rvCacheBlockZeroSpanValid(base: base, byteCount: byteCount),
      let count = RvCacheBlockMaintenance.touchedBlockCount(base: base, byteCount: byteCount)
    else { return false }
    cacheBlockZeroBlocks(base, count)
    return true
  }
#endif
