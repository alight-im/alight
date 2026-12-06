/// Coarse user-exception cause delivered upward to the process exception
/// composition. Runtime-code selection and exception-channel policy are not
/// architecture work; this classification preserves the architectural causes
/// Tarwin §11.4 names without collapsing distinct control-flow and
/// shadow-stack failures.
public enum X64UserExceptionKind: UInt8, Equatable, Sendable {
  case instructionAbort = 0
  case dataAbort = 1
  case alignment = 2
  case controlFlow = 3
  case shadowStack = 4
  case debug = 5
  case floatingPointAccess = 6
  case undefinedInstruction = 7
  case arithmeticTrap = 8
  case securityViolation = 9
  case unknown = 10
}

public enum X64ExtendedVectorTrap: UInt8, Equatable, Sendable {
  case amx = 0
}

/// The architecture half of x64 exception dispatch. The only recoverable
/// kernel-fault outcomes are native-probe recovery and copy fixup: a
/// dispatcher-proved native-probe trap resumes the hit's fixed recovery pad,
/// and the exact RIP match proves a
/// §10.3 user-permission copy access. Every other kernel synchronous fault is
/// a panic candidate. Interrupt routing, machine-check ownership,
/// syscall decoding and user exception-channel delivery remain composition
/// responsibilities above this classification.
public enum X64ExceptionDisposition: Equatable, Sendable {
  case systemCall
  case interrupt
  case machineCheck
  case copyFixup(UInt64)
  case nativeProbeTrap(X64ProbeTrapRecovery)
  case enableExtendedVector(X64ExtendedVectorTrap)
  case userFault(X64UserExceptionKind)
  case kernelPanic
}

@_semantics("tarwin.context.any")
private func x64UserPageFaultKind(error rawError: UInt64) -> X64UserExceptionKind {
  let error = X64PageFaultError(rawValue: rawError)
  if error.shadowStackAccess { return .shadowStack }
  if error.reservedBitViolation || error.softwareGuardExtension { return .securityViolation }
  if error.hasReservedOrNewBits { return .unknown }
  return error.instructionFetch ? .instructionAbort : .dataAbort
}

@_semantics("tarwin.context.any")
private func x64UserControlProtectionKind(error rawError: UInt64) -> X64UserExceptionKind {
  let error = X64ControlProtectionError(rawValue: rawError)
  guard !error.hasReservedOrNewBits else { return .unknown }
  if error.isForwardEdgeViolation { return .controlFlow }
  // NEAR-RET, FAR-RET/IRET, RSTORSSP and SETSSBSY failures are all violations
  // of the CET return-address mechanism, even though only the first three are
  // control-transfer backward edges in the architecture's narrower wording.
  if error.causeClass == 1 || error.causeClass == 2 || error.causeClass == 4 || error.causeClass == 5 {
    return .shadowStack
  }
  return .unknown
}

@_semantics("tarwin.context.any")
private func x64LowerUserExceptionKind(
  vector: X64ExceptionVector,
  errorCode: UInt64
) -> X64UserExceptionKind {
  switch vector {
  case .divideError, .overflow, .boundRange:
    return .arithmeticTrap
  case .debug, .breakpoint:
    return .debug
  case .invalidOpcode:
    return .undefinedInstruction
  case .deviceNotAvailable:
    // An exact XFD tile-data trap is lifted to `.enableExtendedVector` by the
    // dispatcher before this helper. Every other #NM is ordinary floating-
    // point/vector access failure evidence.
    return .floatingPointAccess
  case .generalProtection, .invalidTSS, .segmentNotPresent, .stackFault:
    return .unknown
  case .pageFault:
    return x64UserPageFaultKind(error: errorCode)
  case .floatingPointError, .simdFloatingPoint:
    return .floatingPointAccess
  case .alignmentCheck:
    return .alignment
  case .controlProtection:
    return x64UserControlProtectionKind(error: errorCode)
  case .virtualization, .hvInjection, .vmmCommunication, .security:
    return .securityViolation
  default:
    return .unknown
  }
}

/// Classify one architectural vector without allocating or consulting mutable
/// global state. `xfdError` is the IA32_XFD_ERR value preserved in the trap
/// frame by entry for a user #NM; pass zero when XFD is absent or the vector
/// is not #NM. `probeRecovery` is not evidence the architecture discovers:
/// it is the answer the probe dispatcher returned after proving that this
/// kernel-origin trap's program counter belongs to the hit current on this
/// CPU. The frame still owns exact registers and error state; this result
/// says which kernel path may consume them.
@_semantics("tarwin.context.any")
public func x64ExceptionDisposition(
  vector rawVector: UInt64,
  errorCode: UInt64,
  instructionPointer: UInt64,
  fromUser: Bool,
  xfdError: UInt64 = 0,
  probeRecovery: X64ProbeTrapRecovery? = nil,
  copyFaults: X64ExpectedUserCopyFaults
) -> X64ExceptionDisposition {
  if rawVector == X64TrapLayout.syscallVector {
    return fromUser ? .systemCall : .kernelPanic
  }
  guard rawVector <= 255 else { return .kernelPanic }

  let vector = X64ExceptionVector(rawValue: UInt8(rawVector))
  if vector == .machineCheck { return .machineCheck }
  if vector == .nonMaskableInterrupt || rawVector >= 32 { return .interrupt }

  if !fromUser {
    // Probe-trap ownership is established by the dispatcher before exception
    // classification. It precedes every other kernel-fault outcome, including
    // copy fixup, because a program counter in the current probe image is a
    // failed hit by PR-042/PR-045 rather than kernel text.
    if let probeRecovery { return .nativeProbeTrap(probeRecovery) }
    if vector == .pageFault, let fixup = copyFaults.fixup(for: instructionPointer) {
      return .copyFixup(fixup)
    }
    return .kernelPanic
  }

  // A double fault means the kernel could not deliver the first exception;
  // it is fatal independent of which privilege level the first frame came
  // from. The remaining synchronous vectors are user fault evidence.
  if vector == .doubleFault { return .kernelPanic }

  if vector == .deviceNotAvailable, xfdError == x64XFDAMXDataComponentMask {
    return .enableExtendedVector(.amx)
  }
  return .userFault(x64LowerUserExceptionKind(vector: vector, errorCode: errorCode))
}
