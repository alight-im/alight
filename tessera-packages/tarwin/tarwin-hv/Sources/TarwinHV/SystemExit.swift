/// Machine-lifecycle exits carry no register, MMIO or hypercall metadata: the
/// architecture register operands were only routing evidence inside the
/// kernel, and the fixed exit ABI must not republish them as device facts.
private func powerExit(_ reason: GuestExit) -> ExitRecord {
  ExitRecord(reason: reason, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
}

/// Called only for synchronous traps from the stopped AArch64 guest, never
/// EL2 exceptions. HVC is classified before WFI/system-register decode.
/// Register selectors use op0:op1:CRn:CRm:op2 bit order.
public func armSystemExit(
  esr: UInt64, interruptPending: Bool,
  allow: (UInt64, Bool) -> Bool, readGPR: (UInt64) -> UInt64
) -> ExitRecord? {
  if let hypercall = armHypercallExit(esr: esr) {
    // PSCI power-state calls are machine-lifecycle exits, not vendor
    // hypercalls for the monitor to rediscover. SYSTEM_OFF/SYSTEM_RESET are
    // PSCI 0.2; SYSTEM_RESET2 is the PSCI 1.1 reset form. Unknown and CPU
    // power-management functions remain ordinary hypercall exits.
    switch readGPR(0) {
    case 0x8400_0008:
      return powerExit(.shutdown)
    case 0x8400_0009, 0x8400_0012, 0xc400_0012:
      return powerExit(.reset)
    default:
      return hypercall
    }
  }
  guard esr >> 32 == 0, esr & (1 << 25) != 0 else { return nil }
  let ec = (esr >> 26) & 63
  if ec == 1 {
    // WFI's instruction-specific syndrome is zero. In particular bit zero
    // is WFE, not WFI, and the rest of the low syndrome field is RES0.
    guard esr & 0x1ff_ffff == 0 else { return nil }
    return interruptPending ? nil : idleExit()
  }
  guard ec == 0x18 else { return nil }
  // MSR/MRS ISS bits 24...22 are RES0. Validate them before either the
  // delegation policy or a guest register is consulted.
  guard esr & 0x1c0_0000 == 0 else { return nil }
  let selector =
    (esr >> 20 & 3) << 14 | (esr >> 14 & 7) << 11
    | (esr >> 10 & 15) << 7 | (esr >> 1 & 15) << 3 | (esr >> 17 & 7)
  let reg = esr >> 5 & 31
  let write = esr & 1 == 0
  guard allow(selector, write) else { return nil }
  return ExitRecord(
    reason: .systemRegister, address: selector, width: 8, write: write,
    data: write && reg != 31 ? readGPR(reg) : 0, registerIndex: reg)
}

/// VS synchronous traps. A virtual-supervisor environment call is classified
/// before the virtual-instruction decoder; otherwise handle WFI and the CSR
/// operations one exit record can express exactly: pure reads (CSRRS/CSRRC
/// with a zero source) and pure writes (CSRRW/CSRRWI with x0 as destination).
/// CSR operations with both read and write effects are not one exit record;
/// `RVGuestCpu` composes them as an ordered read exit followed by a write
/// exit. Privileged operations and unknown operations remain in the kernel's
/// architecture exception path.
public func rvSystemExit(
  cause: UInt64, hstatus: UInt64, pc: UInt64, stval: UInt64,
  interruptPending: Bool, fetch: (UInt64) -> UInt16?,
  allow: (UInt64, Bool) -> Bool, readGPR: (UInt64) -> UInt64
) -> ExitRecord? {
  if let hypercall = rvHypercallExit(cause: cause) {
    // SBI power-state calls are machine-lifecycle exits. Extension
    // 0x53525354 is SRST; reset types one and two are cold and warm reboot,
    // while type zero is shutdown. Reserved types stay monitor-owned SBI
    // input validation rather than being reinterpreted by the kernel. The
    // legacy shutdown extension has no function identifier.
    let extensionID = readGPR(17)
    if extensionID == 8 { return powerExit(.shutdown) }
    if extensionID == 0x5352_5354 {
      let function = readGPR(16)
      guard function == 0 else { return hypercall }
      // The reset type is architectural uint32 input. Its upper register
      // half is calling-convention padding, never part of the lifecycle
      // decision, exactly as the firmware answering the call interprets it.
      switch readGPR(10) & 0xffff_ffff {
      case 0: return powerExit(.shutdown)
      case 1, 2: return powerExit(.reset)
      default: return hypercall
      }
    }
    return hypercall
  }
  guard cause == 22, hstatus & 0x180 == 0x180, pc & 1 == 0, pc <= UInt64.max - 4 else { return nil }
  let inst: UInt64
  if stval == 0 {
    guard let lo = fetch(pc), lo & 0x7f == 0x73, let hi = fetch(pc + 2) else { return nil }
    inst = UInt64(hi) << 16 | UInt64(lo)
  } else {
    inst = stval
  }
  if inst == 0x1050_0073 && !interruptPending { return idleExit() }
  guard inst >> 32 == 0, inst & 0x7f == 0x73 else { return nil }
  let kind = inst >> 12 & 7
  let sourceSelector = inst >> 15 & 31
  let destination = inst >> 7 & 31
  let write: Bool
  if kind == 1 || kind == 5 {
    // x0 as rd suppresses the CSR read side of CSRRW/CSRRWI, making this a
    // single writable effect exactly representable in an exit record.
    guard destination == 0 else { return nil }
    write = true
  } else if kind == 2 || kind == 3 || kind == 6 || kind == 7 {
    // A zero source suppresses the write side of CSRRS/CSRRC and their
    // immediate forms. The read remains architectural even when rd is x0.
    guard sourceSelector == 0 else { return nil }
    write = false
  } else {
    return nil
  }
  let csr = inst >> 20
  guard allow(csr, write) else { return nil }
  let source = kind >= 5 ? sourceSelector : write ? readGPR(sourceSelector) : 0
  return ExitRecord(
    reason: .systemRegister, address: csr, width: 8, write: write,
    data: write ? source : 0,
    registerIndex: write ? (kind == 1 ? sourceSelector : 0) : destination)
}

/// Compatibility form of the pre-write-delegation decoder. It preserves the
/// old contract exactly: delegated CSR writes are refused and no guest GPR is
/// consulted. New composition uses the `allow`/`readGPR` form above so pure
/// CSRRW/CSRRWI operations can become system-register exits.
public func rvSystemExit(
  cause: UInt64, hstatus: UInt64, pc: UInt64, stval: UInt64,
  interruptPending: Bool, fetch: (UInt64) -> UInt16?,
  allowRead: (UInt64) -> Bool
) -> ExitRecord? {
  rvSystemExit(
    cause: cause, hstatus: hstatus, pc: pc, stval: stval,
    interruptPending: interruptPending, fetch: fetch,
    allow: { csr, write in !write && allowRead(csr) }, readGPR: { _ in 0 })
}

private func idleExit() -> ExitRecord {
  ExitRecord(reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
}
