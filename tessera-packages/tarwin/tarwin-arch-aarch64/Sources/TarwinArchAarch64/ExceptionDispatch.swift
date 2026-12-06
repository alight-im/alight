/// Coarse user-exception cause delivered upward to the process exception
/// composition. Runtime-code selection and exception-channel policy are not
/// architecture work; this classification must preserve every architecturally
/// distinct failure needed by Tarwin §11.4.
public enum ArmUserExceptionKind: UInt8, Equatable, Sendable {
  case instructionAbort = 0
  case dataAbort = 1
  case alignment = 2
  case tagCheck = 3
  case controlFlow = 4
  case shadowStack = 5
  case debug = 6
  case floatingPointAccess = 7
  case undefinedInstruction = 8
  case unsupportedAArch32 = 9
  case unknown = 10
}

public enum ArmExtendedVectorTrap: UInt8, Equatable, Sendable {
  case sve = 0
  case sme = 1
}

/// The architecture half of exception dispatch. The only recoverable
/// kernel-fault outcomes are native-probe recovery and copy fixup: a
/// dispatcher-proved native-probe trap resumes the hit's fixed recovery pad,
/// and the exact access-label match proves the fault came from a §10.3
/// unprivileged user-copy instruction. Every other kernel synchronous fault
/// is a panic candidate. Interrupt routing, RAS analysis, syscall decoding
/// and user exception-channel delivery remain composition responsibilities
/// above this classification.
public enum ArmExceptionDisposition: Equatable, Sendable {
  case systemCall
  case interrupt
  case machineCheck
  case copyFixup(UInt64)
  case nativeProbeTrap(ArmProbeTrapRecovery)
  case enableExtendedVector(ArmExtendedVectorTrap)
  case userFault(ArmUserExceptionKind)
  case kernelPanic
}

@_semantics("tarwin.context.any")
private func armLowerA64SyncDisposition(
  _ syndrome: ArmExceptionSyndrome
) -> ArmExceptionDisposition {
  let exceptionClass = syndrome.exceptionClass
  if exceptionClass == .svc64 {
    // Tarwin's only system-call instruction is svc #0. A nonzero immediate is
    // not a second calling convention; it is user trap evidence.
    return syndrome.immediate16 == 0 ? .systemCall : .userFault(.undefinedInstruction)
  }
  if exceptionClass == .sveAccess { return .enableExtendedVector(.sve) }
  if exceptionClass == .smeAccess { return .enableExtendedVector(.sme) }

  switch exceptionClass {
  case .instructionAbortLower:
    return .userFault(.instructionAbort)
  case .dataAbortLower:
    guard let abort = syndrome.dataAbort, !abort.hasOutOfRangeBits else {
      return .userFault(.unknown)
    }
    if abort.faultStatus.isSynchronousTagCheckFault { return .userFault(.tagCheck) }
    if abort.guardedControlStackAccess { return .userFault(.shadowStack) }
    return .userFault(.dataAbort)
  case .pcAlignment, .spAlignment:
    return .userFault(.alignment)
  case .pointerAuthentication, .branchTarget, .floatingPointPointerAuthentication:
    return .userFault(.controlFlow)
  case .guardedControlStack:
    return .userFault(.shadowStack)
  case .breakpointLower, .softwareStepLower, .watchpointLower,
    .breakpointInstruction64, .vectorCatch32:
    return .userFault(.debug)
  case .simdFloatingPointAccess, .floatingPointException64:
    return .userFault(.floatingPointAccess)
  case .trappedWait, .illegalExecutionState, .svc32, .hvc64, .smc64,
    .systemInstruction64, .eretTrap, .mopsException, .breakpointInstruction32:
    return .userFault(.undefinedInstruction)
  default:
    return .userFault(.unknown)
  }
}

/// Classify one architectural exception slot and syndrome without allocating
/// or consulting mutable global state. The frame still owns exact registers;
/// this result says which kernel path may consume them.
@_semantics("tarwin.context.any")
public func armExceptionDisposition(
  slot: ArmExceptionVectorSlot,
  syndrome: ArmExceptionSyndrome,
  exceptionLink: UInt64,
  probeRecovery: ArmProbeTrapRecovery? = nil,
  copyFaults: ArmExpectedUserCopyFaults
) -> ArmExceptionDisposition {
  if slot.isInterrupt { return .interrupt }

  // IRQ/FIQ are handled above; the remaining modulo-four classes are sync and
  // SError in architectural vector order.
  if slot.rawValue & 3 == 3 { return .machineCheck }

  switch slot {
  case .lowerA64Sync:
    return armLowerA64SyncDisposition(syndrome)
  case .lowerA32Sync:
    // Tarwin user processes are AArch64. A lower-AArch32 vector is therefore
    // process execution-state failure, never a kernel fault.
    return .userFault(.unsupportedAArch32)
  case .currentSP0Sync, .currentSPxSync:
    // Probe-trap ownership is established by the dispatcher before exception
    // classification. It precedes every other kernel-fault outcome, including
    // copy fixup, because a program counter in the current probe image is a
    // failed hit by PR-042/PR-045 rather than kernel text.
    if let probeRecovery { return .nativeProbeTrap(probeRecovery) }
    if syndrome.exceptionClass == .dataAbortCurrent,
      let fixup = copyFaults.fixup(for: exceptionLink)
    {
      return .copyFixup(fixup)
    }
    return .kernelPanic
  default:
    // The architectural table has no other synchronous slots. Reserved future
    // slots cannot be represented by the enum; this branch is defense against
    // a composition-constructed raw value becoming one in a future train.
    return .kernelPanic
  }
}
