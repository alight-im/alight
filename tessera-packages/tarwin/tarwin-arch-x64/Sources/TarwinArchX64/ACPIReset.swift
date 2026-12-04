/// ACPI's platform reset register as an x64 architecture primitive. The
/// reset mechanism is firmware-described rather than architectural CPU
/// state: a byte write of the FADT's reset value to the FADT's reset
/// register is the machine's terminal reset request (ACPI 6.4; Tarwin
/// §§5.2, 26.1 and 30.3). Device quiescing, rollback and multi-processor
/// stopping belong to the power transition, not to this exact write.
///
/// The ACPI contract admits system memory, system I/O and PCI configuration
/// space. This primitive implements the two directly addressable spaces.
/// A PCI-configuration reset register is refused rather than translated
/// through assumptions about a host bridge: its segment/bus/device/function
/// routing is firmware-composition evidence and needs the PCI enumerator's
/// exact ECAM owner.
public enum X64ACPIResetAddressSpace: UInt8, Equatable, Sendable {
  case systemMemory = 0
  case systemIO = 1
}

/// A validated byte-wide FADT reset register. ACPI requires an eight-bit
/// register at bit offset zero. Wider or bitfield interpretations are not
/// reset registers: writing neighboring bits could alter unrelated platform
/// state immediately before the terminal transition.
public struct X64ACPIResetRegister: Equatable, Sendable {
  public let space: X64ACPIResetAddressSpace
  public let address: UInt64
  public let value: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    space rawSpace: UInt8, bitWidth: UInt8, bitOffset: UInt8,
    address: UInt64, value: UInt8
  ) {
    guard bitWidth == 8, bitOffset == 0, address != 0,
      let space = X64ACPIResetAddressSpace(rawValue: rawSpace)
    else { return nil }
    if space == .systemIO {
      guard address <= UInt64(UInt16.max) else { return nil }
    }
    self.space = space
    self.address = address
    self.value = value
  }
}

/// Whether the one-byte write was issued. There is no success result for
/// the reset itself: when the platform accepts it this kernel instance does
/// not continue. `.refused` means no access reached the machine.
public enum X64ACPIResetWrite: Equatable, Sendable {
  case issued
  case refused
}

/// Validate the write contract without issuing it. This is the check a
/// power machine performs at discovery time so shutdown-policy code never
/// rediscovers malformed firmware state in the terminal transition.
@_semantics("tarwin.context.any")
public func x64ACPIResetWriteValid(_ register: X64ACPIResetRegister) -> Bool {
  switch register.space {
  case .systemIO:
    return x64PortAccessValid(UInt16(truncatingIfNeeded: register.address), width: 1)
  case .systemMemory:
    return true
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Issue a system-I/O reset write. The caller owns the serialized terminal
  /// transition; no retry, delay, triple fault or legacy port fallback is
  /// hidden here because those are separate failure-recovery policy.
  @_semantics("tarwin.context.any")
  public func x64ACPIResetSystemIO(_ register: X64ACPIResetRegister) -> X64ACPIResetWrite {
    guard register.space == .systemIO, x64ACPIResetWriteValid(register),
      let port = UInt16(exactly: register.address)
    else { return .refused }
    x64PortWrite8(port, register.value)
    return .issued
  }

  /// Issue a system-memory reset write through a caller-pinned kernel
  /// mapping of the register's physical address. The power composition has
  /// already proved that `mappedAddress` is that exact byte's kernel virtual
  /// address and that the mapping remains present; this primitive performs
  /// the architecture's one ordered MMIO byte store and cannot infer success
  /// or failure from control returning briefly.
  @_semantics("tarwin.context.any")
  public func x64ACPIResetSystemMemory(
    _ register: X64ACPIResetRegister, mappedAddress: UInt64, la57: Bool
  ) -> X64ACPIResetWrite {
    guard register.space == .systemMemory,
      x64MMIOWrite8(address: mappedAddress, value: register.value, la57: la57)
    else { return .refused }
    return .issued
  }
#endif
