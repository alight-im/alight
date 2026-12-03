/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. The image is independent
/// of machine contexts and user trap frames so nested kernel use cannot alias
/// scheduler switch state. It is the standard (non-compacted) XSAVE image for
/// Tarwin's eager x87/SSE/AVX mask.
public enum X64KernelFloatingPointLayout {
  public static let xsave = 0
  public static let size = 1024
  public static let alignment = 64
  public static let eagerXSaveMask = X64MachineContextLayout.eagerXSaveMask

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_fp_save")
  @_semantics("tarwin.context.any")
  private func x64FPSave(_ storage: UInt64)

  @_extern(c, "tarwin_x64_fp_restore")
  @_semantics("tarwin.context.any")
  private func x64FPRestore(_ storage: UInt64)

  /// Save the live ordinary x87/SSE/AVX register set into pinned private
  /// kernel storage. This is only the copy primitive: the scheduler's bracket
  /// owns interrupt exclusion, nesting, lane identity and the obligation to
  /// restore before returning toward the execution lane that owns the state.
  @_semantics("tarwin.context.any")
  @unsafe public func saveX64KernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard X64KernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    x64FPSave(storage)
    return true
  }

  /// Restore one state previously saved by `saveX64KernelFloatingPointState`.
  /// The caller must not use this as user-frame reconstruction; user frames
  /// remain owned by exception entry/exit.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreX64KernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard X64KernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    x64FPRestore(storage)
    return true
  }
#endif
