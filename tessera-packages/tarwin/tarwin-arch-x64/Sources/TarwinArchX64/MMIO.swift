/// Whether an address can perform one naturally aligned x64 kernel MMIO
/// access. The architecture port operates on kernel virtual addresses after
/// the memory composition has published device memory; it never guesses a
/// physical-to-direct-map translation. Natural alignment and the canonical
/// kernel half are architectural preconditions, while device decoding and
/// serialization remain composition work.
@_semantics("tarwin.context.any")
public func x64MMIOAccessValid(_ address: UInt64, width: UInt8, la57: Bool) -> Bool {
  guard width == 1 || width == 2 || width == 4 || width == 8 else { return false }
  return x64CanonicalKernelAddress(address, la57: la57)
    && address & (UInt64(width) - 1) == 0
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_load8") private func mmioLoad8(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_load16") private func mmioLoad16(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_load32") private func mmioLoad32(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_load64") private func mmioLoad64(_ address: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_store8") private func mmioStore8(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_store16") private func mmioStore16(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_store32") private func mmioStore32(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_store64") private func mmioStore64(_ address: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_mmio_order") private func mmioOrder()

  /// Exact scalar MMIO loads. The assembly boundary performs one access of the
  /// named width and orders speculation after it; caller-owned device
  /// serialization decides when such a load is safe.
  @_semantics("tarwin.context.any")
  public func x64MMIORead8(address: UInt64, la57: Bool) -> UInt8? {
    guard x64MMIOAccessValid(address, width: 1, la57: la57) else { return nil }
    return UInt8(truncatingIfNeeded: mmioLoad8(address))
  }

  @_semantics("tarwin.context.any")
  public func x64MMIORead16(address: UInt64, la57: Bool) -> UInt16? {
    guard x64MMIOAccessValid(address, width: 2, la57: la57) else { return nil }
    return UInt16(truncatingIfNeeded: mmioLoad16(address))
  }

  @_semantics("tarwin.context.any")
  public func x64MMIORead32(address: UInt64, la57: Bool) -> UInt32? {
    guard x64MMIOAccessValid(address, width: 4, la57: la57) else { return nil }
    return UInt32(truncatingIfNeeded: mmioLoad32(address))
  }

  @_semantics("tarwin.context.any")
  public func x64MMIORead64(address: UInt64, la57: Bool) -> UInt64? {
    guard x64MMIOAccessValid(address, width: 8, la57: la57) else { return nil }
    return mmioLoad64(address)
  }

  /// Exact scalar MMIO stores. A true result means the validated instruction
  /// was issued and ordered by the primitive; device acknowledgment semantics
  /// belong to that device's contract.
  @_semantics("tarwin.context.any")
  public func x64MMIOWrite8(address: UInt64, value: UInt8, la57: Bool) -> Bool {
    guard x64MMIOAccessValid(address, width: 1, la57: la57) else { return false }
    mmioStore8(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func x64MMIOWrite16(address: UInt64, value: UInt16, la57: Bool) -> Bool {
    guard x64MMIOAccessValid(address, width: 2, la57: la57) else { return false }
    mmioStore16(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func x64MMIOWrite32(address: UInt64, value: UInt32, la57: Bool) -> Bool {
    guard x64MMIOAccessValid(address, width: 4, la57: la57) else { return false }
    mmioStore32(address, UInt64(value))
    return true
  }

  @_semantics("tarwin.context.any")
  public func x64MMIOWrite64(address: UInt64, value: UInt64, la57: Bool) -> Bool {
    guard x64MMIOAccessValid(address, width: 8, la57: la57) else { return false }
    mmioStore64(address, value)
    return true
  }

  /// Architectural ordering fence for compositions that combine MMIO with
  /// ordinary memory publication. It does not replace a device-specific
  /// completion readback where the device contract requires one.
  @_semantics("tarwin.context.any")
  public func x64MMIOOrder() { mmioOrder() }
#endif
