/// The architectural instruction that caused a hypercall exit. Register
/// operands remain in the stopped vCPU's register bank; the VMM reads them
/// through the same architectural register interface used for every other
/// exit instead of the kernel inventing a hypercall ABI.
public enum HypercallKind: Equatable {
  case hvc, vmcall, vmmcall, sbiEcall
}

public struct HypercallInfo {
  public let kind: HypercallKind
  /// The architecture-defined immediate operand, or zero when the instruction
  /// encoding has none (x64 VMMCALL/VMCALL and the RISC-V ECALL encoding).
  public let immediate: UInt64
  /// True for an AArch32 HVC trap on an aarch64 virtual machine. The trigger
  /// remains architecturally exact rather than widening its registers in the
  /// kernel.
  public let aarch32: Bool

  public init(kind: HypercallKind, immediate: UInt64, aarch32: Bool = false) {
    self.kind = kind
    self.immediate = immediate
    self.aarch32 = aarch32
  }
}

/// Decode the HVC exception syndrome without re-executing guest memory.
/// ESR bits 63...32 and 24...16 are RES0 for the HVC syndrome; accepting them
/// would make a malformed trap indistinguishable from a valid immediate.
public func armHypercallExit(esr: UInt64) -> ExitRecord? {
  guard esr & (1 << 25) != 0, esr & 0xffff_ffff_0000_0000 == 0,
    esr & 0x00ff_0000 == 0
  else { return nil }
  let ec = (esr >> 26) & 63
  let aarch32: Bool
  if ec == 0x16 {
    aarch32 = false
  } else if ec == 0x12 {
    aarch32 = true
  } else {
    return nil
  }
  let immediate = esr & 0xffff
  return ExitRecord(
    reason: .hypercall, address: 0, width: 0, write: false, data: 0,
    registerIndex: 0,
    hypercall: HypercallInfo(kind: .hvc, immediate: immediate, aarch32: aarch32))
}

/// VMX basic exit reason 18 is VMCALL. The caller supplies the basic reason
/// after removing VMX's non-basic exit-summary bits.
public func vmxHypercallExit(basicReason: UInt64) -> ExitRecord? {
  guard basicReason == 18 else { return nil }
  return ExitRecord(
    reason: .hypercall, address: 0, width: 0, write: false, data: 0,
    registerIndex: 0, hypercall: HypercallInfo(kind: .vmcall, immediate: 0))
}

/// SVM intercept exit code 0x81 is VMMCALL. SVM and VMX encodings remain
/// distinct because their hypercall register conventions are not interchangeable.
public func svmHypercallExit(exitCode: UInt64) -> ExitRecord? {
  guard exitCode == 0x81 else { return nil }
  return ExitRecord(
    reason: .hypercall, address: 0, width: 0, write: false, data: 0,
    registerIndex: 0, hypercall: HypercallInfo(kind: .vmmcall, immediate: 0))
}

/// Exception cause 10 is an environment call from VS-mode. Interrupt causes
/// have the XLEN high bit set and therefore cannot equal this value.
public func rvHypercallExit(cause: UInt64) -> ExitRecord? {
  guard cause == 10 else { return nil }
  return ExitRecord(
    reason: .hypercall, address: 0, width: 0, write: false, data: 0,
    registerIndex: 0, hypercall: HypercallInfo(kind: .sbiEcall, immediate: 0))
}
