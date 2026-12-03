/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. Scalar FP state and the
/// vector-control words have fixed offsets; the v0...v31 area is machine-
/// dependent because rv64.base makes RVV mandatory while leaving VLEN to the
/// hart. The layout is independent of machine contexts and user trap frames.
public enum Rv64KernelFloatingPointLayout {
  public static let f0 = 0
  public static let floatingPointBytes = 256
  public static let fcsr = 256
  public static let vectorType = 264
  public static let vectorLength = 272
  public static let vectorStart = 280
  public static let vectorCSR = 288
  public static let vectorLengthBytes = 296
  public static let vectorRegisters = 320
  public static let fixedHeaderBytes = 320
  public static let alignment = 64

  @_semantics("tarwin.context.any")
  public static func size(vlenb: UInt64) -> Int? {
    guard let vectorBytes = Rv64MachineContextLayout.vectorRegisterBytes(vlenb: vlenb),
      vectorBytes <= UInt64(Int.max - fixedHeaderBytes)
    else { return nil }
    return fixedHeaderBytes + Int(vectorBytes)
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vlenb: UInt64) -> Bool {
    size(vlenb: vlenb).map { count >= $0 } == true
      && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_fp_save")
  @_semantics("tarwin.context.any")
  private func rvFPSave(_ storage: UInt64, _ vlenb: UInt64)

  @_extern(c, "tarwin_rv64_fp_restore")
  @_semantics("tarwin.context.any")
  private func rvFPRestore(_ storage: UInt64, _ vlenb: UInt64)

  /// Save the live ordinary scalar-FP and complete RVV register set into
  /// pinned private kernel storage. This is only the copy primitive: the
  /// scheduler's bracket owns interrupt exclusion, nesting, lane identity and
  /// the obligation to restore before returning toward the execution lane.
  @_semantics("tarwin.context.any")
  @unsafe public func saveRv64KernelFloatingPointState(
    storage: UInt64, count: Int, vlenb: UInt64
  ) -> Bool {
    guard Rv64KernelFloatingPointLayout.validStorage(
      address: storage, count: count, vlenb: vlenb)
    else { return false }
    rvFPSave(storage, vlenb)
    return true
  }

  /// Restore one state previously saved by `saveRv64KernelFloatingPointState`
  /// on a hart with the same uniform VLEN. User frames remain owned by trap
  /// entry/exit rather than this bracket.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreRv64KernelFloatingPointState(
    storage: UInt64, count: Int, vlenb: UInt64
  ) -> Bool {
    guard Rv64KernelFloatingPointLayout.validStorage(
      address: storage, count: count, vlenb: vlenb)
    else { return false }
    rvFPRestore(storage, vlenb)
    return true
  }
#endif
