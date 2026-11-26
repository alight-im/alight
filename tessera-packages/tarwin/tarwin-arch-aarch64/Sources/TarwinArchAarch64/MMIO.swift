/// First address of Tarwin's aarch64 kernel range for a descriptor format.
///
/// The 48-bit regime uses the upper 2^47 bytes as Tarwin's kernel range even
/// though TTBR1's input half is 48 bits wide; the lower half of that input
/// range is never a kernel object, device or direct-map address. FEAT_LPA2's
/// 52-bit regime uses the whole upper 2^52 bytes required by Tarwin §13.1.
@_semantics("tarwin.context.any")
public func armKernelHalfBase(format: ArmDescriptorFormat) -> UInt64 {
  switch format {
  case .bits48: 0xffff_8000_0000_0000
  case .bits52: 0xfff0_0000_0000_0000
  }
}

/// Whether `address` is in Tarwin's kernel range for `format`. The range is
/// contiguous through `UInt64.max`, and its base is canonical for the regime.
@_semantics("tarwin.context.any")
public func armKernelRangeContains(_ address: UInt64, format: ArmDescriptorFormat) -> Bool {
  address >= armKernelHalfBase(format: format)
}

/// Whether an address can perform one naturally aligned aarch64 kernel MMIO
/// access. The input is a kernel virtual address after the memory composition
/// has published device memory with the required Device-nGnRE or
/// write-combining attributes; this architecture boundary never guesses a
/// physical-to-direct-map translation. Alignment, width and the kernel range
/// are the only facts the architecture can prove; device decoding,
/// serialization and completion semantics remain composition work.
@_semantics("tarwin.context.any")
public func armMMIOAccessValid(
  _ address: UInt64, width: UInt8, format: ArmDescriptorFormat
) -> Bool {
  guard width == 1 || width == 2 || width == 4 || width == 8 else { return false }
  return armKernelRangeContains(address, format: format)
    && address & (UInt64(width) - 1) == 0
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load8") private func mmioLoad8(_ address: UInt64) -> UInt8
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load16") private func mmioLoad16(_ address: UInt64) -> UInt16
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load32") private func mmioLoad32(_ address: UInt64) -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_load64") private func mmioLoad64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store8") private func mmioStore8(_ address: UInt64, _ value: UInt8)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store16") private func mmioStore16(_ address: UInt64, _ value: UInt16)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store32") private func mmioStore32(_ address: UInt64, _ value: UInt32)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_store64") private func mmioStore64(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_order") private func mmioOrder()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_mmio_sync") private func mmioSync()

  /// Exact scalar MMIO loads in the device memory ordering domain. Swift has
  /// no volatile memory model, so each passes through the assembly boundary,
  /// which emits exactly one architected access of the named width bracketed
  /// by system-domain ordering barriers. A nil result means validation failed;
  /// a non-nil value is exactly what the device or memory aperture returned.
  @_semantics("tarwin.context.any")
  public func armMMIORead8(address: UInt64, format: ArmDescriptorFormat) -> UInt8? {
    guard armMMIOAccessValid(address, width: 1, format: format) else { return nil }
    return mmioLoad8(address)
  }

  @_semantics("tarwin.context.any")
  public func armMMIORead16(address: UInt64, format: ArmDescriptorFormat) -> UInt16? {
    guard armMMIOAccessValid(address, width: 2, format: format) else { return nil }
    return mmioLoad16(address)
  }

  @_semantics("tarwin.context.any")
  public func armMMIORead32(address: UInt64, format: ArmDescriptorFormat) -> UInt32? {
    guard armMMIOAccessValid(address, width: 4, format: format) else { return nil }
    return mmioLoad32(address)
  }

  @_semantics("tarwin.context.any")
  public func armMMIORead64(address: UInt64, format: ArmDescriptorFormat) -> UInt64? {
    guard armMMIOAccessValid(address, width: 8, format: format) else { return nil }
    return mmioLoad64(address)
  }

  /// Exact scalar MMIO stores. A true result means the validated access was
  /// issued by the primitive; it is not a device acknowledgment. Device
  /// contracts that need completion evidence still require their own readback
  /// or status protocol.
  @_semantics("tarwin.context.any")
  public func armMMIOWrite8(
    address: UInt64, value: UInt8, format: ArmDescriptorFormat
  ) -> Bool {
    guard armMMIOAccessValid(address, width: 1, format: format) else { return false }
    mmioStore8(address, value)
    return true
  }

  @_semantics("tarwin.context.any")
  public func armMMIOWrite16(
    address: UInt64, value: UInt16, format: ArmDescriptorFormat
  ) -> Bool {
    guard armMMIOAccessValid(address, width: 2, format: format) else { return false }
    mmioStore16(address, value)
    return true
  }

  @_semantics("tarwin.context.any")
  public func armMMIOWrite32(
    address: UInt64, value: UInt32, format: ArmDescriptorFormat
  ) -> Bool {
    guard armMMIOAccessValid(address, width: 4, format: format) else { return false }
    mmioStore32(address, value)
    return true
  }

  @_semantics("tarwin.context.any")
  public func armMMIOWrite64(
    address: UInt64, value: UInt64, format: ArmDescriptorFormat
  ) -> Bool {
    guard armMMIOAccessValid(address, width: 8, format: format) else { return false }
    mmioStore64(address, value)
    return true
  }

  /// System-domain ordering barrier for compositions that deliberately group
  /// MMIO operations. It does not replace a device-specific completion read.
  @_semantics("tarwin.context.any")
  public func armMMIOOrder() { mmioOrder() }

  /// System-domain completion and instruction synchronization barrier for an
  /// MMIO sequence whose next operation depends on all prior accesses being
  /// complete in the system domain.
  @_semantics("tarwin.context.any")
  public func armMMIOSync() { mmioSync() }
#endif
