/// System I/O ports: the x64 address space beside memory, where the
/// platform's legacy devices and several ACPI registers live (the
/// power-management timer and control blocks, the reset register, the
/// interrupt controllers a kernel masks at boot, the configuration ports of
/// a machine without ECAM).
///
/// A port access is one IN or OUT of the width named. Which ports exist and
/// who may touch them is the caller's knowledge: the kernel reaches a port
/// only for a register that firmware tables describe. User-mode port access is
/// never an IOPL bypass; where composition grants it, the exact complete TSS
/// permission bitmap of `IOPermissions.swift` is the only mechanism.
#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_in8") private func portIn8(_ port: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_in16") private func portIn16(_ port: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_in32") private func portIn32(_ port: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_out8") private func portOut8(_ port: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_out16") private func portOut16(_ port: UInt64, _ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_port_out32") private func portOut32(_ port: UInt64, _ value: UInt64)

  @_semantics("tarwin.context.any")
  public func x64PortRead8(_ port: UInt16) -> UInt8 {
    UInt8(truncatingIfNeeded: portIn8(UInt64(port)))
  }

  /// Nil for a port whose two bytes would run past the last port.
  @_semantics("tarwin.context.any")
  public func x64PortRead16(_ port: UInt16) -> UInt16? {
    guard x64PortAccessValid(port, width: 2) else { return nil }
    return UInt16(truncatingIfNeeded: portIn16(UInt64(port)))
  }

  /// Nil for a port whose four bytes would run past the last port.
  @_semantics("tarwin.context.any")
  public func x64PortRead32(_ port: UInt16) -> UInt32? {
    guard x64PortAccessValid(port, width: 4) else { return nil }
    return UInt32(truncatingIfNeeded: portIn32(UInt64(port)))
  }

  @_semantics("tarwin.context.any")
  public func x64PortWrite8(_ port: UInt16, _ value: UInt8) {
    portOut8(UInt64(port), UInt64(value))
  }

  /// False, writing nothing, for a port whose two bytes would run past the
  /// last port.
  @_semantics("tarwin.context.any")
  public func x64PortWrite16(_ port: UInt16, _ value: UInt16) -> Bool {
    guard x64PortAccessValid(port, width: 2) else { return false }
    portOut16(UInt64(port), UInt64(value))
    return true
  }

  /// False, writing nothing, for a port whose four bytes would run past the
  /// last port.
  @_semantics("tarwin.context.any")
  public func x64PortWrite32(_ port: UInt16, _ value: UInt32) -> Bool {
    guard x64PortAccessValid(port, width: 4) else { return false }
    portOut32(UInt64(port), UInt64(value))
    return true
  }
#endif

/// Whether an access of `width` bytes at `port` stays inside the 65,536
/// ports. An access that wraps is undefined on some processors and reaches
/// port 0 on others.
@_semantics("tarwin.context.any")
public func x64PortAccessValid(_ port: UInt16, width: UInt8) -> Bool {
  guard width == 1 || width == 2 || width == 4 else { return false }
  return UInt32(port) + UInt32(width) <= 0x1_0000
}
