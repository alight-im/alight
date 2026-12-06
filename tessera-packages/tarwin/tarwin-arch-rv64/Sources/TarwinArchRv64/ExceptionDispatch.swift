/// Coarse user-exception cause delivered upward to the process exception
/// composition. Runtime-code selection and exception-channel policy are not
/// architecture work; this classification preserves every rv64 distinction
/// needed by Tarwin §11.4, including physical access faults that can never be
/// demand-page resolutions.
public enum RvUserExceptionKind: UInt8, Equatable, Sendable {
  case instructionAbort = 0
  case dataAbort = 1
  case memoryAccess = 2
  case alignment = 3
  case controlFlow = 4
  case shadowStack = 5
  case debug = 6
  case undefinedInstruction = 7
  case unknown = 8
}

/// The architecture half of rv64 exception dispatch. The only recoverable
/// kernel-fault outcomes are native-probe recovery and copy fixup: a
/// dispatcher-proved native-probe trap resumes the hit's fixed recovery pad,
/// and the exact sepc match proves a load/store page fault came from a §10.3
/// user-permission copy access. Every other kernel synchronous fault is a
/// panic candidate. Interrupt routing, RAS analysis, syscall decoding and
/// user exception-channel delivery remain composition responsibilities above
/// this classification.
public enum RvExceptionDisposition: Equatable, Sendable {
  case systemCall
  case interrupt
  case machineCheck
  case copyFixup(UInt64)
  case nativeProbeTrap(RvProbeTrapRecovery)
  case userFault(RvUserExceptionKind)
  case kernelPanic
}

@_semantics("tarwin.context.any")
private func rvUserSoftwareCheckKind(_ trapValue: UInt64) -> RvUserExceptionKind {
  let type = RvSoftwareCheckType(rawValue: trapValue)
  if type.isForwardEdgeCFI { return .controlFlow }
  if type.isBackwardEdgeCFI { return .shadowStack }
  return .unknown
}

@_semantics("tarwin.context.any")
private func rvUserExceptionKind(cause: RvTrapCause, trapValue: UInt64) -> RvUserExceptionKind {
  if cause.isInstructionPageFault { return .instructionAbort }
  if cause.isLoadPageFault || cause.isStorePageFault { return .dataAbort }
  if cause.isAccessFault { return .memoryAccess }

  switch cause.code {
  case RvTrapCause.instructionAddressMisaligned.code,
    RvTrapCause.loadAddressMisaligned.code,
    RvTrapCause.storeAddressMisaligned.code:
    return .alignment
  case RvTrapCause.illegalInstruction.code:
    return .undefinedInstruction
  case RvTrapCause.breakpoint.code:
    return .debug
  case RvTrapCause.softwareCheck.code:
    return rvUserSoftwareCheckKind(trapValue)
  default:
    return .unknown
  }
}

/// Classify one architectural `scause` without allocating or consulting
/// mutable global state. `exceptionPC` is the frame's sepc and `trapValue` its
/// stval. The frame still owns exact registers; this result says which kernel
/// path may consume them.
@_semantics("tarwin.context.any")
public func rvExceptionDisposition(
  cause: RvTrapCause,
  trapValue: UInt64,
  exceptionPC: UInt64,
  fromUser: Bool,
  probeRecovery: RvProbeTrapRecovery? = nil,
  copyFaults: RvExpectedUserCopyFaults
) -> RvExceptionDisposition {
  if cause.isInterrupt { return .interrupt }
  if cause == .hardwareError { return .machineCheck }

  if cause.isEnvironmentCallFromUser {
    // An environment-call-from-U cause with SPP set is impossible evidence:
    // the architectural cause records the privilege the ecall executed from.
    return fromUser ? .systemCall : .kernelPanic
  }

  if !fromUser {
    // Probe-trap ownership is established by the dispatcher before exception
    // classification. It precedes every other kernel-fault outcome, including
    // copy fixup, because a program counter in the current probe image is a
    // failed hit by PR-042/PR-045 rather than kernel text.
    if let probeRecovery { return .nativeProbeTrap(probeRecovery) }
    if (cause.isLoadPageFault || cause.isStorePageFault),
      let fixup = copyFaults.fixup(for: exceptionPC)
    {
      return .copyFixup(fixup)
    }
    return .kernelPanic
  }

  // Environment calls from S/VS/M cannot originate in the user half of an
  // S-mode Tarwin trap. Unknown future causes remain user-visible as unknown
  // execution evidence rather than being collapsed into illegal instructions.
  if cause == .environmentCallFromS || cause == .environmentCallFromVS
    || cause == .environmentCallFromM
  {
    return .kernelPanic
  }

  return .userFault(rvUserExceptionKind(cause: cause, trapValue: trapValue))
}
