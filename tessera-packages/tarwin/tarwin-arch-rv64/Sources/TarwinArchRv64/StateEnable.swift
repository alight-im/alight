/// Smstateen/Ssstateen state-enable control for rv64.
///
/// The state-enable CSRs close covert channels created by architectural
/// state that has no `sstatus` XS field. Tarwin's hart entries initialize the
/// supervisor `sstateen0...3` registers to zero and prove the zero readback:
/// no user thread may reach custom state, Zcmt `jvt` or any reserved future
/// extension state that the kernel does not context-switch. This file owns
/// the portable encodings for that reset contract and for the per-vCPU
/// `hstateen0...3` half of hypervisor control.
///
/// The bit positions are the ratified RV64 forms. `sstateen` has only the
/// low thirty-two bits because every control inherently inaccessible to user
/// mode lives in the upper half of `mstateen`/`hstateen` alone. In
/// `hstateen0`, bits 55, 56 and 61 are WPRI even though the first two have
/// machine-level meanings (`SRMCFG` and `P1P13`): a hypervisor cannot grant a
/// guest those machine-level controls. `hstateen1...3` currently define only
/// their bit-63 access control for the matching supervisor register.
public enum Rv64StateEnable0 {
  /// Access to custom state.
  public static let custom: UInt64 = 1 << 0
  /// Access to `fcsr` when floating-point-in-integer-register extensions are
  /// implemented. It is read-only zero on Tarwin's mandatory misa.F machines.
  public static let floatingPointCSR: UInt64 = 1 << 1
  /// Access to the Zcmt `jvt` CSR.
  public static let jumpVectorTable: UInt64 = 1 << 2
  /// Access to control-transfer-record state.
  public static let controlTransferRecords: UInt64 = 1 << 54
  /// Machine-level access to the Ssqosid `srmcfg` CSR. This bit is WPRI in
  /// `hstateen0` and is never part of a guest-control image.
  public static let machineQoSIDConfiguration: UInt64 = 1 << 55
  /// Machine-level access to privileged-1.13 `hedelegh`. This bit is WPRI in
  /// `hstateen0` and is never part of a guest-control image.
  public static let machinePrivilege113Delegation: UInt64 = 1 << 56
  /// Access to Sdtrig context CSRs (`scontext` and, at machine level,
  /// `hcontext`).
  public static let debugTriggerContext: UInt64 = 1 << 57
  /// Access to the interrupt-file state reached through the AIA.
  public static let interruptFile: UInt64 = 1 << 58
  /// Access to AIA state not governed by the interrupt-file or indirect-CSR
  /// controls.
  public static let advancedInterruptArchitecture: UInt64 = 1 << 59
  /// Access to the indirect CSR window used by Sscsrind.
  public static let indirectCSR: UInt64 = 1 << 60
  /// Access to environment-configuration CSRs.
  public static let environmentConfiguration: UInt64 = 1 << 62
  /// Access to the matching state-enable CSR at the next lower privilege.
  public static let stateEnable: UInt64 = 1 << 63

  /// Bits architectural in `hstateen0`. The machine-only SRMCFG and P1P13
  /// positions, every reserved low bit and bit 61 are deliberately absent.
  public static let hypervisorDefinedMask: UInt64 = custom | floatingPointCSR
    | jumpVectorTable | controlTransferRecords | debugTriggerContext
    | interruptFile | advancedInterruptArchitecture | indirectCSR
    | environmentConfiguration | stateEnable

  /// Bits architectural in `sstateen0`: the user-reachable low controls.
  /// Tarwin's admitted reset value is still zero; this mask exists so evidence
  /// decoders can distinguish defined-but-disabled state from reserved state.
  public static let supervisorDefinedMask: UInt64 = custom | floatingPointCSR
    | jumpVectorTable
}

/// Whether a candidate `hstateen` word uses only architectural control bits
/// for its register index. Register zero has the rich encoding above;
/// registers one through three currently define only bit 63. Nonzero WPRI or
/// reserved state is malformed evidence, never a request hardware may
/// reinterpret.
@_semantics("tarwin.context.any")
public func rv64HypervisorStateEnableValid(_ value: UInt64, index: UInt8) -> Bool {
  switch index {
  case 0:
    return value & ~Rv64StateEnable0.hypervisorDefinedMask == 0
  case 1, 2, 3:
    return value & ~Rv64StateEnable0.stateEnable == 0
  default:
    return false
  }
}

/// Validate the architectural four-register hypervisor state-enable tuple in
/// ascending register order. The tuple is exact control state: it is not a
/// policy decision about which of the legal controls a virtual machine should
/// receive. Composition chooses that policy from what it can context-switch
/// or virtualize, while publication readback proves whether WARL hardware
/// accepted it.
@_semantics("tarwin.context.any")
public func rv64HypervisorStateEnablesValid(_ words: borrowing InlineArray<4, UInt64>) -> Bool {
  var index = 0
  while index < 4 {
    guard rv64HypervisorStateEnableValid(words[index], index: UInt8(index)) else { return false }
    index += 1
  }
  return true
}

/// Tarwin's supervisor reset contract for one `sstateen` register. Every
/// register must read exactly zero after the entry writes zero. A read-only
/// one bit means user mode can reach extension state the kernel neither
/// contexts nor admits, so the hart is not a Tarwin boot hart.
@_semantics("tarwin.context.any")
public func rv64SupervisorStateEnableResetValid(_ value: UInt64, index: UInt8) -> Bool {
  index < 4 && value == 0
}
