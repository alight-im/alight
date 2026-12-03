/// x64 AMX lazy-state architectural encodings.
///
/// XCR0 makes the two AMX state components architecturally present: component
/// 17 (XTILECFG) and component 18 (XTILEDATA). The per-thread lazy boundary is
/// IA32_XFD bit 18: the architecture's dynamic user component is XTILEDATA,
/// so arming that bit makes the first AMX use trap once without forcing every
/// non-AMX thread to pay tile-data save/restore cost. IA32_XFD_ERR uses the
/// same component bit to identify the trap.
public let x64XSaveAMXComponentMask: UInt64 = (UInt64(1) << 17) | (UInt64(1) << 18)
public let x64XFDAMXDataComponentMask: UInt64 = UInt64(1) << 18
public let x64IA32XFDMSR: UInt32 = 0x1c4
public let x64IA32XFDErrMSR: UInt32 = 0x1c5

/// Per-thread extended-vector admission. Ordinary x87/SSE/AVX state is not in
/// this mask because §12.10 makes it eager for every thread.
public struct X64UserVectorAccessMask: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let amx = Self(rawValue: 1 << 0)

  @_semantics("tarwin.context.any")
  public init?(trap: X64ExtendedVectorTrap) {
    switch trap {
    case .amx: self = .amx
    }
  }

  @_semantics("tarwin.context.any")
  public static var ordinaryUserThread: Self { Self() }
}

/// Decode the Tarwin per-thread mask represented by IA32_XFD. Other XFD bits
/// are machine/future-component control and are not interpreted here; they
/// must be preserved by publication rather than cleared.
@_semantics("tarwin.context.any")
public func x64XFDUserAccessMask(_ value: UInt64) -> X64UserVectorAccessMask {
  if value & x64XFDAMXDataComponentMask == 0 { return .amx }
  return X64UserVectorAccessMask()
}

/// Construct the IA32_XFD value for one incoming user thread. Clearing bit 18
/// admits AMX; setting it arms the first-use trap. Every unrelated bit is
/// preserved exactly.
@_semantics("tarwin.context.any")
public func x64XFDValue(
  current: UInt64, userAccess: X64UserVectorAccessMask
) -> UInt64 {
  if userAccess.contains(.amx) {
    return current & ~x64XFDAMXDataComponentMask
  }
  return current | x64XFDAMXDataComponentMask
}

/// XFD state for the initial entry of an ordinary user thread: AMX is lazy,
/// so the trap is armed even though the machine's XCR0 may already contain
/// both architectural tile components.
@_semantics("tarwin.context.any")
public func x64XFDInitialUserValue(current: UInt64) -> UInt64 {
  x64XFDValue(current: current, userAccess: .ordinaryUserThread)
}

/// Clear the trap whose first use was classified by exception dispatch. A
/// repeated trap is idempotent at the control encoding; ownership, mask update
/// and state allocation remain the scheduler's serialized lazy-state operation.
@_semantics("tarwin.context.any")
public func x64XFDAfterFirstUseTrap(
  current: UInt64, trap: X64ExtendedVectorTrap
) -> UInt64 {
  guard let unit = X64UserVectorAccessMask(trap: trap) else { return current }
  return x64XFDValue(
    current: current, userAccess: x64XFDUserAccessMask(current).union(unit))
}

/// Whether XCR0 contains the complete AMX pair. A partial pair is never a
/// Tarwin encoding: tile configuration and tile data are architectural state
/// for one unit and must become visible together.
@_semantics("tarwin.context.any")
public func x64XCR0AMXEnabled(_ value: UInt64) -> Bool {
  value & x64XSaveAMXComponentMask == x64XSaveAMXComponentMask
}

/// Construct the machine XCR0 value used after CPUID proves AMX and XFD. The
/// baseline x87/SSE/AVX bits must already be exact, bit 63 must remain clear,
/// and a pre-existing partial AMX pair is rejected rather than normalized.
/// Other supported components are preserved for the machine composition.
@_semantics("tarwin.context.any")
public func x64XCR0AMXMachineValue(current: UInt64) -> UInt64? {
  guard current & 7 == 7, current & (UInt64(1) << 63) == 0 else { return nil }
  let existing = current & x64XSaveAMXComponentMask
  guard existing == 0 || existing == x64XSaveAMXComponentMask else { return nil }
  return current | x64XSaveAMXComponentMask
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read IA32_XFD. The caller must have CPUID XFD evidence; an MSR access on
  /// unsupported hardware is a machine-configuration fault, never a recovery
  /// path for user state.
  @_semantics("tarwin.context.any")
  public func x64ReadXFD() -> UInt64 {
    x64MSR(x64IA32XFDMSR)
  }

  /// Publish one incoming thread's lazy AMX admission on the current logical
  /// CPU. The read-modify-write preserves unrelated XFD component bits and the
  /// readback prevents a silent write-only publication mistake. Machine-wide
  /// XFD support and CPU serialization are composition prerequisites.
  @_semantics("tarwin.context.any")
  public func x64PublishXFDUserAccess(_ userAccess: X64UserVectorAccessMask) -> Bool {
    let next = x64XFDValue(current: x64ReadXFD(), userAccess: userAccess)
    x64WriteMSR(x64IA32XFDMSR, next)
    return x64ReadXFD() == next
  }
#endif
