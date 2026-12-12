import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinTaskCore

/// Architecture-entry composition of trap evidence before exception-channel
/// delivery. The architecture packages intentionally classify exceptions and
/// decode memory faults as independent halves because neither may know memory
/// ownership or TIR policy. At a real trap boundary those halves are not
/// independent: a kernel user-copy fault must enter the memory owner before
/// its architecture fixup is evidence of failure, because a resolvable fault
/// retries the copy instruction rather than taking the failure path. This
/// type is the single lifecycle join that preserves that order on every
/// supported ISA.
///
/// Each entry first asks the architecture memory-fault decoder. A decoded
/// fault is converted and resolved through TA-090 exactly once, whether it
/// came from user execution, a kernel user-copy access or other kernel
/// execution. Only when no memory fault exists does the architecture exception
/// dispatcher classify the trap. A memory-shaped trap whose decoder refuses
/// malformed, privilege-mismatched or non-demand-paging evidence is invalid
/// machine evidence here; it is never reinterpreted as an immediate copy
/// fixup, a nearest-named user exception or ordinary kernel panic evidence by
/// the later classifier. The single architected exception is a lower-AArch64
/// data abort with DFSC 0x21 and no table-walk or guarded-control-stack
/// contradiction: exact user alignment evidence belongs to section 11.4
/// rather than demand paging, so it falls through with FAR as its proven
/// faulting address.
///
/// Non-user architecture dispositions pass through unchanged. User faults are
/// projected with the same syndrome/vector/cause evidence that classified
/// them and then enter TA-091 exactly once. Before either decode or
/// classification the composition proves those scalars are the values pinned
/// in the same architecture trap frame whose registers may be captured;
/// independently restated trap evidence is invalid machine evidence.
/// `directFaultingAddress` remains
/// explicit architecture evidence for a non-memory exception, exactly as in
/// TA-091; memory faults use the decoded faulting address instead.
@safe
public enum LifecycleArchitectureTrapComposition {
  /// Result of one aarch64 trap-entry composition.
  public enum Aarch64Outcome: Equatable, Sendable {
    case systemCall
    case interrupt
    case machineCheck
    case copyFixup(UInt64)
    case nativeProbeTrap(ArmProbeTrapRecovery)
    case enableExtendedVector(ArmExtendedVectorTrap)
    case kernelPanic
    case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
    case userFault(LifecycleUserExceptionTrapComposition.Outcome)
    case invalidMachineEvidence
  }

  /// Result of one x64 trap-entry composition.
  public enum X64Outcome: Equatable, Sendable {
    case systemCall
    case interrupt
    case machineCheck
    case copyFixup(UInt64)
    case nativeProbeTrap(X64ProbeTrapRecovery)
    case enableExtendedVector(X64ExtendedVectorTrap)
    case kernelPanic
    case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
    case userFault(LifecycleUserExceptionTrapComposition.Outcome)
    case invalidMachineEvidence
  }

  /// Result of one rv64 trap-entry composition.
  public enum Rv64Outcome: Equatable, Sendable {
    case systemCall
    case interrupt
    case machineCheck
    case copyFixup(UInt64)
    case nativeProbeTrap(RvProbeTrapRecovery)
    case kernelPanic
    case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
    case userFault(LifecycleUserExceptionTrapComposition.Outcome)
    case invalidMachineEvidence
  }

  // Invariant: `frame` was first proved non-nil and large enough for the
  // offset by the caller. The offset itself is a public architecture-layout
  // word inside that proved extent.
  @_semantics("tarwin.context.any")
  private static func frameWord(_ frame: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    unsafe frame.baseAddress.unsafelyUnwrapped.load(fromByteOffset: offset, as: UInt64.self)
  }

  /// Prove that the scalar evidence passed to the architecture decoders is
  /// the evidence preserved in the same pinned aarch64 trap allocation whose
  /// registers may later be captured. Lifecycle never treats independently
  /// supplied scalars as a substitute for this binding.
  // Invariant: every load is behind the allocation-size, non-nil-base and
  // sixteen-byte alignment proof; all offsets are ArmTrapLayout words inside
  // the complete 864-byte entry allocation.
  @_semantics("tarwin.context.any")
  @unsafe private static func validAarch64Evidence(
    frame: UnsafeRawBufferPointer,
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome,
    faultAddress: UInt64,
    exceptionLink: UInt64
  ) -> Bool {
    guard frame.count >= ArmTrapLayout.allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & 15 == 0
    else { return false }
    return unsafe (
      frameWord(frame, at: ArmTrapLayout.vectorSlotKind) == UInt64(slot.rawValue)
        && frameWord(frame, at: ArmTrapLayout.faultAddress) == faultAddress
        && frameWord(frame, at: ArmTrapLayout.esr) == syndrome.rawValue
        && frameWord(frame, at: ArmTrapLayout.elr) == exceptionLink)
  }

  /// Prove the same scalar/frame binding for one x64 trap allocation.
  // Invariant: every load is behind the allocation-size, non-nil-base and
  // X64TrapLayout alignment proof; all offsets are public words inside the
  // complete allocation.
  @_semantics("tarwin.context.any")
  @unsafe private static func validX64Evidence(
    frame: UnsafeRawBufferPointer,
    vector: UInt64,
    errorCode: UInt64,
    faultAddress: UInt64,
    instructionPointer: UInt64,
    fromUser: Bool,
    xfdError: UInt64
  ) -> Bool {
    guard frame.count >= X64TrapLayout.allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & UInt(X64TrapLayout.alignment - 1) == 0
    else { return false }
    return unsafe (
      frameWord(frame, at: X64TrapLayout.vector) == vector
        && frameWord(frame, at: X64TrapLayout.error) == errorCode
        && frameWord(frame, at: X64TrapLayout.cr2) == faultAddress
        && frameWord(frame, at: X64TrapLayout.rip) == instructionPointer
        && frameWord(frame, at: X64TrapLayout.fromUser) == (fromUser ? 1 : 0)
        && frameWord(frame, at: X64TrapLayout.xfdError) == xfdError)
  }

  /// Prove the same scalar/frame binding for one rv64 trap allocation.
  // Invariant: every load is behind the allocation-size, non-nil-base and
  // Rv64TrapLayout alignment proof; all offsets are public words inside the
  // complete allocation.
  @_semantics("tarwin.context.any")
  @unsafe private static func validRv64Evidence(
    frame: UnsafeRawBufferPointer,
    cause: RvTrapCause,
    trapValue: UInt64,
    exceptionPC: UInt64,
    fromUser: Bool
  ) -> Bool {
    guard frame.count >= Rv64TrapLayout.allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & UInt(Rv64TrapLayout.alignment - 1) == 0
    else { return false }
    return unsafe (
      frameWord(frame, at: Rv64TrapLayout.scause) == cause.rawValue
        && frameWord(frame, at: Rv64TrapLayout.stval) == trapValue
        && frameWord(frame, at: Rv64TrapLayout.sepc) == exceptionPC
        && frameWord(frame, at: Rv64TrapLayout.fromUser) == (fromUser ? 1 : 0))
  }

  /// Whether the aarch64 trap is in an instruction/data-abort class the
  /// memory decoder must adjudicate. This guard is what prevents a malformed
  /// abort from falling through to the copy-fixup half of exception dispatch.
  @_semantics("tarwin.context.any")
  private static func aarch64MemoryAbortCandidate(
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome
  ) -> Bool {
    switch slot {
    case .lowerA64Sync, .currentSP0Sync, .currentSPxSync:
      // A lower/current mismatched abort class is impossible architectural
      // evidence even though it cannot enter the memory owner. Keeping every
      // abort class in the candidate set makes that contradiction fail here
      // instead of falling through to the coarse nearest-named user fault.
      return syndrome.exceptionClass == .instructionAbortLower
        || syndrome.exceptionClass == .dataAbortLower
        || syndrome.exceptionClass == .instructionAbortCurrent
        || syndrome.exceptionClass == .dataAbortCurrent
    default:
      return false
    }
  }

  /// Whether a refused aarch64 abort is nevertheless exact direct user
  /// alignment evidence. Only a lower-AArch64 data abort can carry that user
  /// meaning; the same status in a current-EL trap is kernel evidence and must
  /// not borrow the user exception path.
  @_semantics("tarwin.context.any")
  private static func directUserAlignmentAbort(
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome
  ) -> Bool {
    slot == .lowerA64Sync && syndrome.exceptionClass == .dataAbortLower
      && LifecycleUserExceptionProjection.aarch64DataAbortIsDirectAlignment(syndrome)
  }

  /// Whether the rv64 cause is memory evidence the architecture decoder must
  /// adjudicate. Access faults are included even though they are physical or
  /// device failures rather than demand-page input: refusing them here keeps
  /// that non-owner memory evidence from acquiring a nearest-named user or
  /// copy-fixup meaning in the later classifier. Store access faults are also
  /// the Zicfiss shadow-stack encoding; the decoder itself distinguishes
  /// those rule violations from physical-memory failures.
  @_semantics("tarwin.context.any")
  private static func rv64MemoryFaultCandidate(cause: RvTrapCause) -> Bool {
    cause.isInstructionPageFault || cause.isLoadPageFault || cause.isStorePageFault
      || cause.isAccessFault
  }

  /// Compose one aarch64 trap entry. `faultAddress` is FAR evidence and
  /// `exceptionLink` the interrupted instruction link used by both the
  /// architecture decoders; `directFaultingAddress` is separately supplied by
  /// the architecture entry for non-memory user faults and is not inferred
  /// here. The copy-fault table must be the exact table installed for the
  /// user-copy instructions of this kernel image.
  ///
  /// `frame`, register storage and backtrace storage follow the pinning and
  /// callback non-reentrancy contracts of TA-090 and TA-091. They are not
  /// projected for interrupts, system calls, probes, vector first-use traps,
  /// malformed evidence or memory outcomes that return before capture.
  // Invariant: memory decoding precedes exception disposition. A decoded
  // memory fault enters the memory owner at most once, and exception delivery
  // receives either no memory evidence or the validated evidence of the same
  // trap, never a mixture of two architectural interpretations.
  @_semantics("tarwin.context.any")
  @unsafe public static func deliverAarch64(
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome,
    faultAddress: UInt64,
    exceptionLink: UInt64,
    copyFaults: ArmExpectedUserCopyFaults,
    translationControl: UInt64,
    probeRecovery: ArmProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    trapCodeAt: (UInt64) -> UInt16?,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeRawBufferPointer,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    handlePageFault: (PageFault) -> PageFaultOutcome,
    sendExceptionCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordExceptionCrashReport: (ExceptionMessage) -> Bool,
    sendBackingCrashReport: (BackingFailureEvidence) -> Void = { _ in },
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> Aarch64Outcome {
    guard unsafe validAarch64Evidence(
      frame: frame,
      slot: slot,
      syndrome: syndrome,
      faultAddress: faultAddress,
      exceptionLink: exceptionLink)
    else { return .invalidMachineEvidence }

    if let decoded = armMemoryFault(
      slot: slot,
      syndrome: syndrome,
      faultAddress: faultAddress,
      exceptionLink: exceptionLink,
      copyFaults: copyFaults,
      translationControl: translationControl)
    {
      guard let fault = LifecycleMemoryFaultTranslation.Fault(decoded)
      else { return .invalidMachineEvidence }
      let outcome = unsafe LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
        lifecycle: &lifecycle,
        faulting: token,
        fault: fault,
        frame: frame,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .memoryFault(outcome)
    }

    let directAlignmentAbort = directUserAlignmentAbort(slot: slot, syndrome: syndrome)
    guard directAlignmentAbort || !aarch64MemoryAbortCandidate(slot: slot, syndrome: syndrome)
    else { return .invalidMachineEvidence }

    switch armExceptionDisposition(
      slot: slot,
      syndrome: syndrome,
      exceptionLink: exceptionLink,
      probeRecovery: probeRecovery,
      copyFaults: copyFaults)
    {
    case .systemCall:
      return .systemCall
    case .interrupt:
      return .interrupt
    case .machineCheck:
      return .machineCheck
    case .copyFixup(let fixup):
      return .copyFixup(fixup)
    case .nativeProbeTrap(let recovery):
      return .nativeProbeTrap(recovery)
    case .enableExtendedVector(let unit):
      return .enableExtendedVector(unit)
    case .kernelPanic:
      return .kernelPanic
    case .userFault(let kind):
      let decision = LifecycleUserExceptionProjection.projectAarch64(
        kind: kind,
        syndrome: syndrome,
        interruptedPC: exceptionLink,
        trapCodeAt: trapCodeAt)
      let outcome = unsafe LifecycleUserExceptionTrapComposition.deliver(
        lifecycle: &lifecycle,
        faulting: token,
        decision: decision,
        memoryFault: nil,
        faultingAddress: directAlignmentAbort ? faultAddress : directFaultingAddress,
        frame: frame,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .userFault(outcome)
    }
  }

  /// Compose one x64 trap entry. `vector`, `errorCode`, `faultAddress` (CR2),
  /// `instructionPointer`, `fromUser` and `xfdError` must be the exact pinned
  /// frame evidence of one trap. `directFaultingAddress` is separately
  /// supplied by the architecture entry for non-memory user faults and is not
  /// inferred here. `x64FSBase` and `x64State` are the interrupted thread's
  /// exact context-switch/public-register evidence used only if capture or
  /// backing-failure termination is reached.
  ///
  /// The copy-fault table must be the exact table installed for the user-copy
  /// instructions of this kernel image. A #PF whose error decoder refuses the
  /// evidence returns invalid machine evidence before exception dispatch, so
  /// reserved-bit, SGX, unknown-bit or internally contradictory input cannot
  /// become an immediate copy fixup.
  // Invariant: memory decoding precedes exception disposition. A decoded
  // memory fault enters the memory owner at most once, and x64 public crash
  // evidence is collected only by the terminal backing-failure path.
  @_semantics("tarwin.context.any")
  @unsafe public static func deliverX64(
    vector: UInt64,
    errorCode: UInt64,
    faultAddress: UInt64,
    instructionPointer: UInt64,
    fromUser: Bool,
    xfdError: UInt64 = 0,
    probeRecovery: X64ProbeTrapRecovery? = nil,
    copyFaults: X64ExpectedUserCopyFaults,
    directFaultingAddress: UInt64,
    trapCodeAt: (UInt64) -> UInt16?,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64,
    x64State: X64PublicCrashRegisterState? = nil,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    handlePageFault: (PageFault) -> PageFaultOutcome,
    sendExceptionCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordExceptionCrashReport: (ExceptionMessage) -> Bool,
    sendBackingCrashReport: (BackingFailureEvidence) -> Void = { _ in },
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> X64Outcome {
    guard unsafe validX64Evidence(
      frame: frame,
      vector: vector,
      errorCode: errorCode,
      faultAddress: faultAddress,
      instructionPointer: instructionPointer,
      fromUser: fromUser,
      xfdError: xfdError)
    else { return .invalidMachineEvidence }

    if let decoded = x64MemoryFault(
      vector: vector,
      errorCode: errorCode,
      faultAddress: faultAddress,
      instructionPointer: instructionPointer,
      fromUser: fromUser,
      copyFaults: copyFaults)
    {
      guard let fault = LifecycleMemoryFaultTranslation.Fault(decoded)
      else { return .invalidMachineEvidence }
      let outcome = unsafe LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
        lifecycle: &lifecycle,
        faulting: token,
        fault: fault,
        frame: frame,
        x64FSBase: x64FSBase,
        x64State: x64State,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .memoryFault(outcome)
    }

    guard vector != UInt64(X64ExceptionVector.pageFault.rawValue)
    else { return .invalidMachineEvidence }

    switch x64ExceptionDisposition(
      vector: vector,
      errorCode: errorCode,
      instructionPointer: instructionPointer,
      fromUser: fromUser,
      xfdError: xfdError,
      probeRecovery: probeRecovery,
      copyFaults: copyFaults)
    {
    case .systemCall:
      return .systemCall
    case .interrupt:
      return .interrupt
    case .machineCheck:
      return .machineCheck
    case .copyFixup(let fixup):
      return .copyFixup(fixup)
    case .nativeProbeTrap(let recovery):
      return .nativeProbeTrap(recovery)
    case .enableExtendedVector(let unit):
      return .enableExtendedVector(unit)
    case .kernelPanic:
      return .kernelPanic
    case .userFault(let kind):
      // The vector input is widened for the frame word. Do not narrow it with
      // a trapping integer conversion if coarse classification ever returns a
      // user fault for out-of-range scalar evidence; reject that contradiction
      // as machine evidence instead.
      guard vector <= UInt64(UInt8.max) else { return .invalidMachineEvidence }
      let exceptionVector = X64ExceptionVector(rawValue: UInt8(vector))
      let decision = LifecycleUserExceptionProjection.projectX64(
        kind: kind,
        vector: exceptionVector,
        interruptedPC: instructionPointer,
        trapCodeAt: trapCodeAt)
      let outcome = unsafe LifecycleUserExceptionTrapComposition.deliver(
        lifecycle: &lifecycle,
        faulting: token,
        decision: decision,
        memoryFault: nil,
        faultingAddress: directFaultingAddress,
        frame: frame,
        x64FSBase: x64FSBase,
        x64State: x64State,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .userFault(outcome)
    }
  }

  /// Compose one rv64 trap entry. `cause`, `trapValue` (stval), `exceptionPC`
  /// (sepc), `fromUser`, the post-trap page-table `leaf` and
  /// `shadowStackInstruction` must be evidence of one trap. The caller reads
  /// the instruction through its fault-recoverable user-memory edge before
  /// supplying the shadow-stack Boolean; this composition never performs a
  /// second user read to classify it. `directFaultingAddress` is separately
  /// supplied by the architecture entry for non-memory user faults.
  ///
  /// The copy-fault table must be the exact table installed for the user-copy
  /// instructions of this kernel image. Page-fault and access-fault causes
  /// are memory candidates even when the architecture decoder refuses them,
  /// so physical access failures and contradictory shadow-stack evidence
  /// cannot fall through to the copy-fixup classifier.
  // Invariant: memory decoding precedes exception disposition. A decoded
  // memory fault enters the memory owner at most once, and exception delivery
  // receives either no memory evidence or the validated evidence of the same
  // trap, never a mixture of two architectural interpretations.
  @_semantics("tarwin.context.any")
  @unsafe public static func deliverRv64(
    cause: RvTrapCause,
    trapValue: UInt64,
    exceptionPC: UInt64,
    fromUser: Bool,
    copyFaults: RvExpectedUserCopyFaults,
    leaf: UInt64?,
    shadowStackInstruction: Bool = false,
    probeRecovery: RvProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    trapCodeAt: (UInt64) -> UInt16?,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeRawBufferPointer,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    handlePageFault: (PageFault) -> PageFaultOutcome,
    sendExceptionCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordExceptionCrashReport: (ExceptionMessage) -> Bool,
    sendBackingCrashReport: (BackingFailureEvidence) -> Void = { _ in },
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> Rv64Outcome {
    guard unsafe validRv64Evidence(
      frame: frame,
      cause: cause,
      trapValue: trapValue,
      exceptionPC: exceptionPC,
      fromUser: fromUser)
    else { return .invalidMachineEvidence }

    if let decoded = rvMemoryFault(
      cause: cause,
      trapValue: trapValue,
      exceptionPC: exceptionPC,
      fromUser: fromUser,
      copyFaults: copyFaults,
      leaf: leaf,
      shadowStackInstruction: shadowStackInstruction)
    {
      guard let fault = LifecycleMemoryFaultTranslation.Fault(decoded)
      else { return .invalidMachineEvidence }
      let outcome = unsafe LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
        lifecycle: &lifecycle,
        faulting: token,
        fault: fault,
        frame: frame,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .memoryFault(outcome)
    }

    guard !rv64MemoryFaultCandidate(cause: cause) else { return .invalidMachineEvidence }

    switch rvExceptionDisposition(
      cause: cause,
      trapValue: trapValue,
      exceptionPC: exceptionPC,
      fromUser: fromUser,
      probeRecovery: probeRecovery,
      copyFaults: copyFaults)
    {
    case .systemCall:
      return .systemCall
    case .interrupt:
      return .interrupt
    case .machineCheck:
      return .machineCheck
    case .copyFixup(let fixup):
      return .copyFixup(fixup)
    case .nativeProbeTrap(let recovery):
      return .nativeProbeTrap(recovery)
    case .kernelPanic:
      return .kernelPanic
    case .userFault(let kind):
      let decision = LifecycleUserExceptionProjection.projectRv64(
        kind: kind,
        cause: cause,
        interruptedPC: exceptionPC,
        trapCodeAt: trapCodeAt)
      let outcome = unsafe LifecycleUserExceptionTrapComposition.deliver(
        lifecycle: &lifecycle,
        faulting: token,
        decision: decision,
        memoryFault: nil,
        faultingAddress: directFaultingAddress,
        frame: frame,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        handlePageFault: handlePageFault,
        sendExceptionCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordExceptionCrashReport: recordExceptionCrashReport,
        sendBackingCrashReport: sendBackingCrashReport,
        recordBackingCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .userFault(outcome)
    }
  }
}
