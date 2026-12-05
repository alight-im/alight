/// Data-cache maintenance of exact byte ranges for non-coherent device and
/// control-memory composition. CTR_EL0.DminLine is implementation discovery,
/// never a guessed line size: it is the log2 word count of the smallest data
/// or unified cache line, so the byte stride is four bytes shifted by it.
public enum ArmCacheMaintenanceOperation: UInt8, Equatable, Sendable {
  /// Write back every dirty line the range touches, keeping it valid.
  case clean = 0
  /// Write back and then invalidate every line the range touches.
  case flush = 1
  /// Invalidate without a writeback. Dirty bytes in a touched line are
  /// destroyed, so this operation is admitted only for whole-line ownership.
  case invalidate = 2
}

public enum ArmCacheMaintenanceGeometry {
  /// The data-cache maintenance stride discovered from one CTR_EL0 value.
  @_semantics("tarwin.context.any")
  public static func dataLineStride(control: UInt64) -> UInt64 {
    UInt64(4) << ((control >> 16) & 0xf)
  }

  /// Number of cache lines of `stride` touched by a nonempty representable
  /// byte range. The first and last lines count even when the range occupies
  /// only one byte of them. Nil for empty, overflowing or malformed input.
  @_semantics("tarwin.context.any")
  public static func touchedLineCount(base: UInt64, byteCount: UInt64, stride: UInt64) -> UInt64? {
    guard byteCount != 0, stride != 0, stride & (stride - 1) == 0 else { return nil }
    let (last, overflow) = base.addingReportingOverflow(byteCount - 1)
    guard !overflow else { return nil }
    let first = base & ~(stride - 1)
    return (last - first) / stride + 1
  }

  /// Aligned operand of touched line `index`, in ascending maintenance order.
  @_semantics("tarwin.context.any")
  public static func touchedLine(base: UInt64, byteCount: UInt64, stride: UInt64, index: UInt64) -> UInt64? {
    guard let count = touchedLineCount(base: base, byteCount: byteCount, stride: stride),
      index < count
    else { return nil }
    return (base & ~(stride - 1)) + index * stride
  }

  /// Whether the byte range is exactly whole cache lines. Invalidate needs
  /// this ownership shape because it discards dirty data instead of writing
  /// it back: partial first or last lines would destroy memory outside the
  /// caller's range.
  @_semantics("tarwin.context.any")
  public static func wholeLineSpanValid(base: UInt64, byteCount: UInt64, stride: UInt64) -> Bool {
    guard stride != 0, stride & (stride - 1) == 0 else { return false }
    return byteCount != 0 && base & (stride - 1) == 0 && byteCount & (stride - 1) == 0
      && touchedLineCount(base: base, byteCount: byteCount, stride: stride) != nil
  }

  /// Validation shared by every freestanding maintenance primitive. Clean
  /// and flush may cover an arbitrary representable nonempty byte range
  /// because they preserve dirty data; invalidate is restricted to the
  /// whole-line ownership shape above.
  @_semantics("tarwin.context.any")
  public static func spanValid(
    base: UInt64, byteCount: UInt64, stride: UInt64,
    operation: ArmCacheMaintenanceOperation
  ) -> Bool {
    if operation == .invalidate {
      return wholeLineSpanValid(base: base, byteCount: byteCount, stride: stride)
    }
    return touchedLineCount(base: base, byteCount: byteCount, stride: stride) != nil
  }
}

/// Validate one maintenance range against an already discovered stride.
@_semantics("tarwin.context.any")
public func armCacheMaintenanceSpanValid(
  base: UInt64, byteCount: UInt64, stride: UInt64,
  operation: ArmCacheMaintenanceOperation
) -> Bool {
  ArmCacheMaintenanceGeometry.spanValid(
    base: base, byteCount: byteCount, stride: stride, operation: operation)
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_ctr") private func readCTR() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_cache_clean_poc_range")
  private func cacheCleanPoCRange(_ base: UInt64, _ byteCount: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_cache_flush_poc_range")
  private func cacheFlushPoCRange(_ base: UInt64, _ byteCount: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_cache_invalidate_poc_range")
  private func cacheInvalidatePoCRange(_ base: UInt64, _ byteCount: UInt64)

  /// Write back every data-cache line the byte range touches to the point of
  /// coherency, keeping the lines valid. The leading system barrier orders
  /// the CPU writes being published ahead of maintenance and the trailing
  /// system barrier orders completion ahead of the device-visible operation
  /// the composition performs next. True means every touched line received
  /// `dc cvac` in ascending address order.
  @_semantics("tarwin.context.any")
  public func armCleanCacheRangeToPointOfCoherence(base: UInt64, byteCount: UInt64) -> Bool {
    let stride = ArmCacheMaintenanceGeometry.dataLineStride(control: readCTR())
    guard armCacheMaintenanceSpanValid(
      base: base, byteCount: byteCount, stride: stride, operation: .clean)
    else { return false }
    cacheCleanPoCRange(base, byteCount)
    return true
  }

  /// Write back and invalidate every data-cache line the byte range touches,
  /// in ascending address order. Flush preserves dirty data even when the
  /// first or last line contains bytes outside the range; those bytes remain
  /// in memory and only their cached copies are invalidated. True means every
  /// touched line received `dc civac` and the completion barrier retired.
  @_semantics("tarwin.context.any")
  public func armFlushCacheRangeToPointOfCoherence(base: UInt64, byteCount: UInt64) -> Bool {
    let stride = ArmCacheMaintenanceGeometry.dataLineStride(control: readCTR())
    guard armCacheMaintenanceSpanValid(
      base: base, byteCount: byteCount, stride: stride, operation: .flush)
    else { return false }
    cacheFlushPoCRange(base, byteCount)
    return true
  }

  /// Invalidate whole data-cache lines after device-visible input. This form
  /// is deliberately restricted to lines the caller owns whole because
  /// `dc ivac` discards dirty data without a writeback. True means every
  /// touched line was invalidated in ascending address order and completion
  /// was ordered ahead of the CPU reads that consume the bytes.
  @_semantics("tarwin.context.any")
  public func armInvalidateCacheRangeToPointOfCoherence(base: UInt64, byteCount: UInt64) -> Bool {
    let stride = ArmCacheMaintenanceGeometry.dataLineStride(control: readCTR())
    guard armCacheMaintenanceSpanValid(
      base: base, byteCount: byteCount, stride: stride, operation: .invalidate)
    else { return false }
    cacheInvalidatePoCRange(base, byteCount)
    return true
  }
#endif
