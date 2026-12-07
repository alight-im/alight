/// RISC-V pointer masking for user, supervisor and guest addresses.
///
/// RVA23 makes Ssnpm mandatory and requires the supervisor execution
/// environment to offer at least PMLEN=0 and PMLEN=7 to user mode. Tarwin's
/// boot entries begin with user masking disabled because firmware-owned
/// `senvcfg` state is otherwise arbitrary. That reset is not the end of the
/// architecture contract: composition may publish an exact thread policy by
/// writing `senvcfg.PMM` through this surface, with readback proving what the
/// WARL field accepted before the thread returns to user mode.
///
/// Pointer masking applies to explicit accesses performed in the privilege
/// mode for which the field is configured. It therefore does not untag a user
/// pointer when the kernel later reads it through sstatus.SUM: the effective
/// privilege of that copy is still supervisor. The portable transformation in
/// this file is the exact architectural substitution the copy boundary must
/// perform before applying Tarwin's canonical low-half user-span rules.
public enum Rv64PointerMaskLength: UInt8, Equatable, Sendable {
  /// Pointer masking disabled. Every effective address is used unchanged.
  case disabled = 0
  /// The RVA23 mandatory selectable mode: ignore seven upper bits.
  case seven = 7
  /// The ratified architecture's wider standardized mode: ignore sixteen
  /// upper bits. It is validated exactly but is not part of the RVA23
  /// minimum application-selection contract.
  case sixteen = 16

  /// The two-bit PMM encoding in `senvcfg`, `henvcfg`, `menvcfg`,
  /// `mseccfg` and `hstatus.HUPMM`.
  @_semantics("tarwin.context.any")
  public var pmmEncoding: UInt64 {
    switch self {
    case .disabled: return 0
    case .seven: return 2
    case .sixteen: return 3
    }
  }

  /// Decode one two-bit PMM field. Encoding one is reserved for a future
  /// width and is malformed evidence here, never a smaller or larger mask.
  @_semantics("tarwin.context.any")
  public init?(pmmEncoding: UInt64) {
    switch pmmEncoding {
    case 0: self = .disabled
    case 2: self = .seven
    case 3: self = .sixteen
    default: return nil
    }
  }
}

/// Shared bit positions of the RV64 two-bit PMM field in every environment
/// configuration register that has one.
public enum Rv64PointerMaskingFields {
  public static let environmentPMMMask: UInt64 = 3 << 32
  public static let hstatusHUPMMShift: UInt8 = 48
  public static let hstatusHUPMMMask: UInt64 = 3 << 48
}

/// Decode the user pointer-mask mode admitted by one `senvcfg` word. Other
/// environment-configuration bits are outside this type and are preserved by
/// replacement; they do not affect this exact field decode.
@_semantics("tarwin.context.any")
public func rv64UserPointerMask(senvcfg: UInt64) -> Rv64PointerMaskLength? {
  Rv64PointerMaskLength(
    pmmEncoding: (senvcfg & Rv64PointerMaskingFields.environmentPMMMask) >> 32)
}

/// Replace only the PMM field of `senvcfg`. The architecture says the change
/// takes effect immediately and needs no `sfence.vma`. WPRI and unrelated
/// feature fields are preserved bit for bit because they belong to the cache,
/// control-flow and device-I/O ordering owners of the same CSR.
@_semantics("tarwin.context.any")
public func rv64EnvironmentConfiguration(
  _ current: UInt64, userPointerMask: Rv64PointerMaskLength
) -> UInt64 {
  (current & ~Rv64PointerMaskingFields.environmentPMMMask)
    | (userPointerMask.pmmEncoding << 32)
}

/// Decode `hstatus.HUPMM`, the mode used for HLV/HSV accesses performed as
/// though in VU-mode while U-mode hypervisor code executes them.
@_semantics("tarwin.context.any")
public func rv64HypervisorUserPointerMask(hstatus: UInt64) -> Rv64PointerMaskLength? {
  Rv64PointerMaskLength(
    pmmEncoding: (hstatus & Rv64PointerMaskingFields.hstatusHUPMMMask)
      >> Rv64PointerMaskingFields.hstatusHUPMMShift)
}

/// Decode the guest VS-mode pointer-mask mode admitted by `henvcfg`.
@_semantics("tarwin.context.any")
public func rv64GuestSupervisorPointerMask(henvcfg: UInt64) -> Rv64PointerMaskLength? {
  Rv64PointerMaskLength(
    pmmEncoding: (henvcfg & Rv64PointerMaskingFields.environmentPMMMask) >> 32)
}

/// The architectural ignore transformation for a virtual effective address.
/// The upper PMLEN bits become the sign extension of bit `63 - PMLEN` of the
/// original address. Disabled masking is bit-exact identity. This function is
/// deliberately independent of Sv48/Sv57: translation validity is judged only
/// after transformation, exactly as hardware does.
@_semantics("tarwin.context.any")
public func rv64PointerMaskTransformVirtual(
  _ address: UInt64, mask: Rv64PointerMaskLength
) -> UInt64 {
  let length = UInt64(mask.rawValue)
  guard length != 0 else { return address }
  let signBitIndex = 63 - length
  let lowMask = (UInt64(1) << (signBitIndex + 1)) - 1
  let sign = (address >> signBitIndex) & 1
  let upper = sign == 0 ? UInt64(0) : ~lowMask
  return upper | (address & lowMask)
}

/// The architectural ignore transformation for a physical or guest-physical
/// effective address. Unlike a virtual address its upper PMLEN bits become
/// zero; there is no physical-address sign extension.
@_semantics("tarwin.context.any")
public func rv64PointerMaskTransformPhysical(
  _ address: UInt64, mask: Rv64PointerMaskLength
) -> UInt64 {
  let length = UInt64(mask.rawValue)
  guard length != 0 else { return address }
  return address & ((UInt64(1) << (64 - length)) - 1)
}

/// Transform a user-supplied effective address for a supervisor-mode kernel
/// access. Hardware does not apply the user mode's mask to the kernel's SUM
/// copy, so the syscall boundary must make the same architectural substitution
/// itself before validating the address against the low user half. A low-half
/// user address with tag bits becomes its untagged low-half object; a value
/// whose post-transform sign bit selects the upper half is rejected later by
/// the ordinary canonical user-span proof rather than being aliased to a user
/// page.
@_semantics("tarwin.context.any")
public func rv64UserPointerForKernelAccess(
  _ address: UInt64, mask: Rv64PointerMaskLength
) -> UInt64 {
  rv64PointerMaskTransformVirtual(address, mask: mask)
}

/// Validate the exact byte span after user-pointer transformation. A
/// zero-length span still performs no access and therefore does not inspect
/// even the masked form of its address operand.
@_semantics("tarwin.context.any")
public func rv64PointerMaskedUserByteSpanValid(
  address: UInt64, count: UInt64, in range: Range<UInt64>,
  mask: Rv64PointerMaskLength
) -> Bool {
  guard count != 0 else { return true }
  let transformed = rv64UserPointerForKernelAccess(address, mask: mask)
  guard transformed >= range.lowerBound, transformed < range.upperBound else { return false }
  return count <= range.upperBound - transformed
}

/// Whether `length` is one of the modes RVA23 requires the execution
/// environment to make selectable for user mode. PMLEN=16 is architectural
/// but outside the profile's minimum and therefore not part of Tarwin's
/// portable user ABI admission; machine-specific composition may expose it
/// only after separate readback evidence.
@_semantics("tarwin.context.any")
public func rv64UserPointerMaskIsProfileSelectable(
  _ length: Rv64PointerMaskLength
) -> Bool {
  length == .disabled || length == .seven
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_read_senvcfg")
  @_semantics("tarwin.context.any")
  private func readEnvironmentConfigurationAssembly() -> UInt64

  @_extern(c, "tarwin_rv64_write_senvcfg")
  @_semantics("tarwin.context.any")
  private func writeEnvironmentConfigurationAssembly(_ value: UInt64)

  /// This hart's decoded user pointer-mask mode. Nil means the reserved PMM
  /// encoding was read, which is malformed machine state rather than a mode
  /// software may infer.
  @_semantics("tarwin.context.any")
  public func rv64ReadUserPointerMask() -> Rv64PointerMaskLength? {
    rv64UserPointerMask(senvcfg: readEnvironmentConfigurationAssembly())
  }

  /// Publish one user pointer-mask mode on this hart and prove exact WARL
  /// readback. The write preserves every unrelated `senvcfg` field. False
  /// means hardware did not accept the requested legal encoding; composition
  /// must not run a thread whose ABI depends on that mode. The operation is
  /// hart-local and serialization with the thread's return-to-user edge is
  /// the scheduler composition's ownership, while the architecture supplies
  /// the immediate-effect CSR transaction itself.
  @_semantics("tarwin.context.any")
  public func rv64WriteUserPointerMask(_ mask: Rv64PointerMaskLength) -> Bool {
    let current = readEnvironmentConfigurationAssembly()
    writeEnvironmentConfigurationAssembly(
      rv64EnvironmentConfiguration(current, userPointerMask: mask))
    return rv64UserPointerMask(senvcfg: readEnvironmentConfigurationAssembly()) == mask
  }
#endif
