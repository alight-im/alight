import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinObject

// Tarwin section 11.4 rule 1 names the full synchronous-fault list:
// alignment faults, undefined instructions, breakpoints, traps listed in
// `.tirtrap`, pointer-authentication and control-flow faults, tag-check
// faults and shadow-stack faults. Memory faults join through TarwinMM
// (`MemoryFaultJoin`); everything else never enters the memory manager at
// all. The architecture ports classify those faults into coarse user kinds
// while deliberately staying below the object/exception layer, and the
// trap-site table lives with the loader's per-process image registration.
// These conversions are the single composition join between the three: the
// architectural kind, the `.tirtrap` lookup and the canonical
// `ExceptionCause`. No function here re-decodes machine registers, and no
// unlisted failure is silently coerced into a named cause.

/// The composition-visible resolution of a non-memory synchronous user
/// fault. `exception` is exact §11.4 evidence deliverable as an exception
/// message. `unmappedEvidence` is architectural evidence the specification
/// does not name — arithmetic traps, floating-point access failures,
/// physical memory-access faults, security-violation classes, unsupported
/// execution states, unknown future encodings, zero trap-site codes and
/// memory faults misrouted past the memory manager. None of these may be
/// coerced into a named user exception: the composition owns their policy
/// (crash evidence, never a guessed cause).
public enum ControlFaultResolution: Equatable, Sendable {
  case exception(ExceptionCause)
  case unmappedEvidence
}

/// Trap-site resolution shared by every architecture. A lookup applies only
/// to trap-instruction-capable kinds (`.undefinedInstruction`, `.debug`):
/// the table lists trap instructions, and a hit proves the faulting program
/// counter is a registered TIR trap. A nonzero table code is the trap's own
/// runtime code; a zero code cannot name any TIR runtime check under the
/// wire contract and falls through to the plain architectural cause rather
/// than producing malformed exception evidence. Memory, alignment,
/// control-flow and tag-check kinds never consult the table: their cause is
/// architectural, and a coincidental program-counter collision with a trap
/// site of an unrelated image must not rewrite it.
@_semantics("tarwin.context.any")
private func trapSiteCause(
  trapCapable: Bool, pc: UInt64, trapSite: (UInt64) -> UInt16?
) -> ExceptionCause? {
  guard trapCapable, let code = trapSite(pc), code != 0 else { return nil }
  return .tirTrap(code: code)
}

/// Resolve one aarch64 non-memory user fault. `.instructionAbort` and
/// `.dataAbort` are the memory manager's input and must reach
/// `MemoryFaultJoin` through TarwinMM instead; their arrival here is a
/// misrouted composition and resolves as unmapped evidence rather than a
/// guessed cause. `.floatingPointAccess` and `.unsupportedAArch32` are not
/// in §11.4's list. `.debug` covers the architecturally merged breakpoint,
/// watchpoint, software-step and `brk` classes: Tarwin exposes no user
/// watchpoint machinery, so non-trap debug evidence is `.breakpoint` —
/// the only debug-class cause the canonical enumeration carries.
@_semantics("tarwin.context.any")
public func tarwinControlFaultResolution(
  armFault kind: ArmUserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ControlFaultResolution {
  let trapCapable = kind == .undefinedInstruction || kind == .debug
  if let trap = trapSiteCause(trapCapable: trapCapable, pc: pc, trapSite: trapSite) {
    return .exception(trap)
  }
  switch kind {
  case .alignment: return .exception(.alignment)
  case .tagCheck: return .exception(.tagCheck)
  case .controlFlow: return .exception(.controlFlow)
  case .shadowStack: return .exception(.shadowStack)
  case .debug: return .exception(.breakpoint)
  case .undefinedInstruction: return .exception(.undefinedInstruction)
  case .instructionAbort, .dataAbort, .floatingPointAccess, .unsupportedAArch32, .unknown:
    return .unmappedEvidence
  }
}

/// The §11.4 cause of an aarch64 non-memory user fault, or nil when the
/// architectural evidence has no canonical cause. Trap-capable kinds carry
/// a nonzero `.tirtrap` code when the faulting program counter is a
/// registered trap site.
@_semantics("tarwin.context.any")
public func tarwinControlFaultCause(
  armFault kind: ArmUserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ExceptionCause? {
  guard case .exception(let cause) = tarwinControlFaultResolution(armFault: kind, at: pc, trapSite: trapSite)
  else { return nil }
  return cause
}

/// Resolve one x64 non-memory user fault. `.controlFlow` is the CET/IBT
/// forward-edge architectural violation: it is not proof of TIR's
/// forward-edge integrity check (the same mechanism guards every user
/// image), so it stays `.controlFlow` without a runtime code, exactly as
/// `ExceptionCause.tirRuntimeCode` documents. Shadow-stack `#CP` classes
/// join to `.shadowStack` whether they arrive through this path or through
/// the memory manager's shadow-stack page fault. `.arithmeticTrap` and
/// `.securityViolation` have no canonical cause in §11.4's list.
@_semantics("tarwin.context.any")
public func tarwinControlFaultResolution(
  x64Fault kind: X64UserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ControlFaultResolution {
  let trapCapable = kind == .undefinedInstruction || kind == .debug
  if let trap = trapSiteCause(trapCapable: trapCapable, pc: pc, trapSite: trapSite) {
    return .exception(trap)
  }
  switch kind {
  case .alignment: return .exception(.alignment)
  case .controlFlow: return .exception(.controlFlow)
  case .shadowStack: return .exception(.shadowStack)
  case .debug: return .exception(.breakpoint)
  case .undefinedInstruction: return .exception(.undefinedInstruction)
  case .instructionAbort, .dataAbort, .floatingPointAccess, .arithmeticTrap,
    .securityViolation, .unknown:
    return .unmappedEvidence
  }
}

/// The §11.4 cause of an x64 non-memory user fault, or nil when the
/// architectural evidence has no canonical cause.
@_semantics("tarwin.context.any")
public func tarwinControlFaultCause(
  x64Fault kind: X64UserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ExceptionCause? {
  guard case .exception(let cause) = tarwinControlFaultResolution(x64Fault: kind, at: pc, trapSite: trapSite)
  else { return nil }
  return cause
}

/// Resolve one rv64 non-memory user fault. `.memoryAccess` is a physical
/// access fault the translation system can never satisfy by demand paging;
/// it is backing/hardware evidence rather than any user exception in
/// §11.4's list. Zicfiss backward-edge violations arrive as `.shadowStack`
/// software checks and join exactly as the other architectures' shadow-stack
/// evidence.
@_semantics("tarwin.context.any")
public func tarwinControlFaultResolution(
  rvFault kind: RvUserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ControlFaultResolution {
  let trapCapable = kind == .undefinedInstruction || kind == .debug
  if let trap = trapSiteCause(trapCapable: trapCapable, pc: pc, trapSite: trapSite) {
    return .exception(trap)
  }
  switch kind {
  case .alignment: return .exception(.alignment)
  case .controlFlow: return .exception(.controlFlow)
  case .shadowStack: return .exception(.shadowStack)
  case .debug: return .exception(.breakpoint)
  case .undefinedInstruction: return .exception(.undefinedInstruction)
  case .instructionAbort, .dataAbort, .memoryAccess, .unknown:
    return .unmappedEvidence
  }
}

/// The §11.4 cause of an rv64 non-memory user fault, or nil when the
/// architectural evidence has no canonical cause.
@_semantics("tarwin.context.any")
public func tarwinControlFaultCause(
  rvFault kind: RvUserExceptionKind, at pc: UInt64,
  trapSite: (UInt64) -> UInt16? = { _ in nil }
) -> ExceptionCause? {
  guard case .exception(let cause) = tarwinControlFaultResolution(rvFault: kind, at: pc, trapSite: trapSite)
  else { return nil }
  return cause
}
