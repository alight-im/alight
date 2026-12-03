/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. The layout is independent
/// of the machine context so a nested bracket can use fixed per-thread or
/// per-CPU storage without aliasing the scheduler's switch frame.
public enum ArmKernelFloatingPointLayout {
  public static let vectors = 0
  public static let fpcr = 512
  public static let fpsr = 520
  public static let size = 528
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_fp_save")
  @_semantics("tarwin.context.any")
  private func armFPSave(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_fp_restore")
  @_semantics("tarwin.context.any")
  private func armFPRestore(_ storage: UInt64)

  /// Save the live ordinary q0...q31/FPCR/FPSR register set into pinned
  /// private kernel storage. This is only the copy primitive: the scheduler's
  /// bracket must first prove interrupt/nesting ownership and which user or
  /// kernel lane the saved state belongs to. `count` is caller evidence about
  /// the pinned allocation and is checked before the assembly boundary.
  @_semantics("tarwin.context.any")
  @unsafe public func saveArmKernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard ArmKernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    armFPSave(storage)
    return true
  }

  /// Restore one state previously saved by `saveArmKernelFloatingPointState`.
  /// The caller must restore before any return toward the execution lane that
  /// owns the state and must not use this as a user-context reconstruction
  /// operation; user frames remain owned by exception entry/exit.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreArmKernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard ArmKernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    armFPRestore(storage)
    return true
  }
#endif
