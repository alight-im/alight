/// Whether an address can perform one naturally aligned rv64 kernel MMIO
/// access. The input is a kernel virtual address after the memory composition
/// has published device memory with the required Svpbmt attributes; this
/// architecture boundary never guesses a physical-to-direct-map translation.
@_semantics("tarwin.context.any")
public func rvMMIOAccessValid(_ address: UInt64, width: UInt8, sv57: Bool) -> Bool {
  guard width == 1 || width == 2 || width == 4 || width == 8 else { return false }
  return rvCanonicalKernelAddress(address, sv57: sv57)
    && address & (UInt64(width) - 1) == 0
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_load8") private func mmioLoad8(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_load16") private func mmioLoad16(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_load32") private func mmioLoad32(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_load64") private func mmioLoad64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_store8") private func mmioStore8(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_store16") private func mmioStore16(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_store32") private func mmioStore32(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_store64") private func mmioStore64(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_mmio_order") private func mmioOrder()

  /// Exact scalar MMIO loads in the architectural I/O ordering domain. Device
  /// serialization and failure semantics remain composition work.
  @_semantics("tarwin.context.any")
  public func rv64MMIORead8(address: UInt64, sv57: Bool = false) -> UInt8? {
    guard rvMMIOAccessValid(address, width: 1, sv57: sv57) else { return nil }
    return UInt8(truncatingIfNeeded: mmioLoad8(address))
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIORead16(address: UInt64, sv57: Bool = false) -> UInt16? {
    guard rvMMIOAccessValid(address, width: 2, sv57: sv57) else { return nil }
    return UInt16(truncatingIfNeeded: mmioLoad16(address))
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIORead32(address: UInt64, sv57: Bool = false) -> UInt32? {
    guard rvMMIOAccessValid(address, width: 4, sv57: sv57) else { return nil }
    return UInt32(truncatingIfNeeded: mmioLoad32(address))
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIORead64(address: UInt64, sv57: Bool = false) -> UInt64? {
    guard rvMMIOAccessValid(address, width: 8, sv57: sv57) else { return nil }
    return mmioLoad64(address)
  }

  /// Exact scalar MMIO stores. A true result means the validated access was
  /// issued in order by the primitive; device acknowledgment semantics belong
  /// to that device's contract.
  @_semantics("tarwin.context.any")
  public func rv64MMIOWrite8(address: UInt64, value: UInt8, sv57: Bool = false) -> Bool {
    guard rvMMIOAccessValid(address, width: 1, sv57: sv57) else { return false }
    mmioStore8(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIOWrite16(address: UInt64, value: UInt16, sv57: Bool = false) -> Bool {
    guard rvMMIOAccessValid(address, width: 2, sv57: sv57) else { return false }
    mmioStore16(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIOWrite32(address: UInt64, value: UInt32, sv57: Bool = false) -> Bool {
    guard rvMMIOAccessValid(address, width: 4, sv57: sv57) else { return false }
    mmioStore32(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func rv64MMIOWrite64(address: UInt64, value: UInt64, sv57: Bool = false) -> Bool {
    guard rvMMIOAccessValid(address, width: 8, sv57: sv57) else { return false }
    mmioStore64(address, value)
    return true
  }

  /// Architectural I/O ordering fence for compositions combining MMIO with
  /// ordinary memory publication. It is not a device completion readback.
  @_semantics("tarwin.context.any")
  public func rv64MMIOOrder() { mmioOrder() }

  /// Send one IMSIC external-interrupt message to another hart's supervisor
  /// interrupt file. `mappedFileAddress` is the already translated kernel
  /// virtual address of that target file's 4 KiB MMIO page, not the physical
  /// address produced by `RvIMSIC.interruptFileAddress`. The identity is the
  /// exact interrupt identity allocated by the interrupt composition; for a
  /// kernel IPI it must be one of the identities reserved for rescheduling,
  /// remote calls or CPU stopping. The write itself is the complete IMSIC
  /// signal: there is no architectural acknowledgment bit to fabricate here.
  @_semantics("tarwin.context.any")
  public func rv64SendIMSICInterrupt(
    mappedFileAddress: UInt64, identity: UInt32, sv57: Bool = false
  ) -> Bool {
    guard mappedFileAddress & 4095 == 0,
      let message = RvIMSIC.message(identity: identity)
    else { return false }
    return rv64MMIOWrite32(address: mappedFileAddress, value: message, sv57: sv57)
  }
#endif
