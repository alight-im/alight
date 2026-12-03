/// Pinned storage layout for one thread's lazily switched AMX state.
///
/// XSAVE's standard (non-compacted) format assigns every component an
/// architecture-enumerated offset independent of the mask used by one save.
/// The scheduler can therefore keep AMX separate from the eager x87/SSE/AVX
/// image, provided the complete area is 64-byte aligned and extends through
/// the end of XTILEDATA. Sizes and offsets are hardware evidence from CPUID
/// leaf D subleaves 17 and 18, never guesses from a machine type.
public struct X64LazyAMXStorageLayout: Equatable, Sendable {
  public static let tileConfigurationComponent: UInt8 = 17
  public static let tileDataComponent: UInt8 = 18
  public static let alignment = 64
  public static let tileConfigurationBytes: UInt64 = 64
  public static let tileDataBytes: UInt64 = 8192

  public let tileConfigurationOffset: UInt64
  public let tileDataOffset: UInt64
  public let storageBytes: UInt64

  @_semantics("tarwin.context.any")
  public init?(tileConfigurationSize: UInt64, tileConfigurationOffset: UInt64,
               tileDataSize: UInt64, tileDataOffset: UInt64) {
    guard tileConfigurationSize == Self.tileConfigurationBytes,
      tileDataSize == Self.tileDataBytes,
      tileConfigurationOffset >= 576, tileDataOffset >= 576,
      tileConfigurationOffset & 63 == 0, tileDataOffset & 63 == 0,
      tileConfigurationOffset <= UInt64.max - tileConfigurationSize,
      tileDataOffset <= UInt64.max - tileDataSize
    else { return nil }

    let configurationEnd = tileConfigurationOffset + tileConfigurationSize
    let dataEnd = tileDataOffset + tileDataSize
    guard configurationEnd <= tileDataOffset || dataEnd <= tileConfigurationOffset
    else { return nil }

    storageBytes = configurationEnd > dataEnd ? configurationEnd : dataEnd
    self.tileConfigurationOffset = tileConfigurationOffset
    self.tileDataOffset = tileDataOffset
  }

  @_semantics("tarwin.context.any")
  public func validStorage(address: UInt64, count: Int) -> Bool {
    count >= 0 && UInt64(count) >= storageBytes
      && address != 0 && address & UInt64(Self.alignment - 1) == 0
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_xsave_mask")
  @_semantics("tarwin.context.any")
  private func x64XSaveMask(_ storage: UInt64, _ mask: UInt64)

  @_extern(c, "tarwin_x64_xrstor_mask")
  @_semantics("tarwin.context.any")
  private func x64XRestoreMask(_ storage: UInt64, _ mask: UInt64)

  /// Save XTILECFG and XTILEDATA for the outgoing lazy-state owner. The caller
  /// has already established that this thread is the AMX owner and holds the
  /// scheduler's interrupt exclusion; the primitive performs no hidden policy.
  @_semantics("tarwin.context.any")
  @unsafe public func saveX64LazyAMXState(
    storage: UInt64, count: Int, layout: X64LazyAMXStorageLayout
  ) -> Bool {
    guard layout.validStorage(address: storage, count: count) else { return false }
    x64XSaveMask(storage, x64XSaveAMXComponentMask)
    return true
  }

  /// Restore one previously saved lazy AMX state before the owning thread can
  /// continue. XFD admission remains per-thread scheduler state and is not
  /// implied by this register-state transfer.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreX64LazyAMXState(
    storage: UInt64, count: Int, layout: X64LazyAMXStorageLayout
  ) -> Bool {
    guard layout.validStorage(address: storage, count: count) else { return false }
    x64XRestoreMask(storage, x64XSaveAMXComponentMask)
    return true
  }
#endif
