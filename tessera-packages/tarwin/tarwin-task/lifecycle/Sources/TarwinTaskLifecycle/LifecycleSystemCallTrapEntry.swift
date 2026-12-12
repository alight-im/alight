import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinDiagnosticsKernel
import TarwinMM
import TarwinSched
import TarwinSyscall
import TarwinSyscallExact
import TarwinTaskCore

/// Final outcome of consuming the mandatory fatal edge of a system-call
/// instruction outside the exact process's LibTessera code. The diagnostic
/// edge has already written TARWIN-S0001 before this composition runs; this
/// outcome is concerned only with execution ownership and process death.
///
/// Section 11.5 admits no manage kill, job kill, jetsam or voluntary exit for
/// security termination. Like a machine fault or backing failure it is the
/// process's abnormal end, so the public termination attribution is `.crashed`
/// with code zero: no user exit path or TIR runtime diagnostic supplied a
/// code. No exception lane or crash-report message is invented because the
/// architecture dispatcher's verdict is not a synchronous user exception.
public enum LifecycleBadSystemCallOriginTerminationOutcome: Equatable, Sendable {
  /// Bad-origin crash won the process death claim. The trapping thread was
  /// already stopped at the system-call boundary and is safe-point evidence
  /// in the returned condemnation sweep.
  case processTerminated(effects: ProcessTerminationEffects, sweep: ThreadStopSweep)
  /// Process death was claimed before this terminal evidence was consumed.
  case processAlreadyTerminated
  /// The generationed token does not name the execution slot that trapped.
  case invalidToken
  /// The token is live but not running. Suspended, stopping and ended threads
  /// cannot newly produce a user system-call instruction at this boundary.
  case invalidFaultingState
  /// Serialized state changed in a way this composition proves impossible.
  case inconsistentTerminationState
}

extension ProcessExecutionLifecycle {
  /// Consume exact dispatcher evidence that a user system-call instruction was
  /// outside LibTessera. The caller must already have proven architectural
  /// frame shape, user entry and image-bound origin; this function performs
  /// the mandatory process-death half without resuming the thread or invoking
  /// any provider. Diagnostics are deliberately outside it: TA-105 writes the
  /// one canonical TARWIN-S0001 report at the dispatch edge before control
  /// reaches this termination composition.
  // Invariant: the trapping thread is already stopped at its system-call
  // boundary, so it is safe-point evidence for the death sweep. No crash
  // reporter or exception lane is offered because this verdict is security
  // termination evidence, not a synchronous exception a handler may repair.
  @_semantics("tarwin.context.any")
  public mutating func terminateForBadSystemCallOrigin(
    faulting token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleBadSystemCallOriginTerminationOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    let claim = terminate(
      .crashed,
      terminationCode: 0,
      resources: resources,
      jobs: &jobs,
      alreadyAtSafePoint: { candidate in
        candidate == token || alreadyAtSafePoint(candidate)
      })
    switch claim {
    case .claimed(let effects, let sweep):
      return .processTerminated(effects: effects, sweep: sweep)
    case .alreadyTerminated, .unauthorized, .invalidCause,
      .inconsistentProcessMembership, .inconsistentRealtimeAccounting:
      return .inconsistentTerminationState
    }
  }
}

/// Result of the complete aarch64 trap boundary. A system-call classification
/// is consumed by exact dispatch before this result exists; it can never be
/// republished by a caller as an undispatched architecture outcome.
public enum LifecycleAarch64TrapBoundaryOutcome: Equatable {
  case interrupt
  case machineCheck
  case kernelPanic
  case copyFixup(UInt64)
  case nativeProbeTrap(ArmProbeTrapRecovery)
  case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
  case userFault(LifecycleUserExceptionTrapComposition.Outcome)
  case invalidMachineEvidence
  case extendedVectorFirstUse(LifecycleExtendedVectorFirstUseOutcome)
  case systemCall(Arm64TrapOutcome)
  case badSystemCallOriginTermination(LifecycleBadSystemCallOriginTerminationOutcome)
  case invalidSystemCallMachineEvidence
  case imageAssociationUnavailable
}

/// Result of the complete x64 trap boundary.
public enum LifecycleX64TrapBoundaryOutcome: Equatable {
  case interrupt
  case machineCheck
  case kernelPanic
  case copyFixup(UInt64)
  case nativeProbeTrap(X64ProbeTrapRecovery)
  case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
  case userFault(LifecycleUserExceptionTrapComposition.Outcome)
  case invalidMachineEvidence
  case extendedVectorFirstUse(LifecycleExtendedVectorFirstUseOutcome)
  case systemCall(X64SyscallOutcome)
  case badSystemCallOriginTermination(LifecycleBadSystemCallOriginTerminationOutcome)
  case invalidSystemCallMachineEvidence
  case imageAssociationUnavailable
}

/// Result of the complete rv64 trap boundary.
public enum LifecycleRv64TrapBoundaryOutcome: Equatable {
  case interrupt
  case machineCheck
  case kernelPanic
  case copyFixup(UInt64)
  case nativeProbeTrap(RvProbeTrapRecovery)
  case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
  case userFault(LifecycleUserExceptionTrapComposition.Outcome)
  case invalidMachineEvidence
  case systemCall(Rv64TrapOutcome)
  case badSystemCallOriginTermination(LifecycleBadSystemCallOriginTerminationOutcome)
  case invalidSystemCallMachineEvidence
  case imageAssociationUnavailable
}

extension TaskLifecycleRegistry {
  /// Prove that the execution evidence attached to a classified system call
  /// is the exact running thread generation and thread/process object
  /// identity that entered the boundary. The architecture classification
  /// itself does not consume lifecycle state, so without this gate a
  /// caller-composed stale or foreign token could still reach the provider,
  /// and a process koid naming another object could select that object's
  /// image evidence for this execution owner. This proof is deliberately
  /// syscall-only: interrupts, probes, copy fixups and kernel evidence are
  /// not execution acts of the interrupted thread, while user faults prove
  /// the same generation in their delivery owner.
  @_semantics("tarwin.context.any")
  private static func validSystemCallExecution(
    lifecycle: borrowing ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    threadKoid: UInt64,
    processKoid: UInt64
  ) -> Bool {
    guard threadKoid == token.id, processKoid == lifecycle.processObjectKoid,
      let snapshot = lifecycle.threadSnapshot(of: token)
    else { return false }
    return snapshot.phase == .running
  }

  /// Translate a non-system-call image-bound outcome into the exact boundary
  /// result. Nil is the single case this boundary consumes: ordinary system
  /// call classification.
  @_semantics("tarwin.context.any")
  private static func aarch64BoundaryOutcome(
    _ outcome: LifecycleImageBoundAarch64TrapOutcome
  ) -> LifecycleAarch64TrapBoundaryOutcome? {
    switch outcome {
    case .entered(.systemCall): return nil
    case .entered(.interrupt): return .interrupt
    case .entered(.machineCheck): return .machineCheck
    case .entered(.copyFixup(let fixup)): return .copyFixup(fixup)
    case .entered(.nativeProbeTrap(let recovery)): return .nativeProbeTrap(recovery)
    case .entered(.enableExtendedVector):
      // TA-104 consumes vector first-use inside the image-bound entry, so this
      // architecture outcome cannot survive it. Treat it as corrupt machine
      // evidence rather than manufacturing a second scheduler edge.
      return .invalidMachineEvidence
    case .entered(.kernelPanic): return .kernelPanic
    case .entered(.memoryFault(let memory)): return .memoryFault(memory)
    case .entered(.userFault(let user)): return .userFault(user)
    case .entered(.invalidMachineEvidence): return .invalidMachineEvidence
    case .extendedVectorFirstUse(let vector): return .extendedVectorFirstUse(vector)
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  @_semantics("tarwin.context.any")
  private static func x64BoundaryOutcome(
    _ outcome: LifecycleImageBoundX64TrapOutcome
  ) -> LifecycleX64TrapBoundaryOutcome? {
    switch outcome {
    case .entered(.systemCall): return nil
    case .entered(.interrupt): return .interrupt
    case .entered(.machineCheck): return .machineCheck
    case .entered(.copyFixup(let fixup)): return .copyFixup(fixup)
    case .entered(.nativeProbeTrap(let recovery)): return .nativeProbeTrap(recovery)
    case .entered(.enableExtendedVector):
      return .invalidMachineEvidence
    case .entered(.kernelPanic): return .kernelPanic
    case .entered(.memoryFault(let memory)): return .memoryFault(memory)
    case .entered(.userFault(let user)): return .userFault(user)
    case .entered(.invalidMachineEvidence): return .invalidMachineEvidence
    case .extendedVectorFirstUse(let vector): return .extendedVectorFirstUse(vector)
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  @_semantics("tarwin.context.any")
  private static func rv64BoundaryOutcome(
    _ outcome: LifecycleImageBoundRv64TrapOutcome
  ) -> LifecycleRv64TrapBoundaryOutcome? {
    switch outcome {
    case .entered(.systemCall): return nil
    case .entered(.interrupt): return .interrupt
    case .entered(.machineCheck): return .machineCheck
    case .entered(.copyFixup(let fixup)): return .copyFixup(fixup)
    case .entered(.nativeProbeTrap(let recovery)): return .nativeProbeTrap(recovery)
    case .entered(.kernelPanic): return .kernelPanic
    case .entered(.memoryFault(let memory)): return .memoryFault(memory)
    case .entered(.userFault(let user)): return .userFault(user)
    case .entered(.invalidMachineEvidence): return .invalidMachineEvidence
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  @inline(__always)
  private static func aarch64SystemCallBoundaryOutcome(
    _ outcome: LifecycleImageBoundAarch64SystemCallOutcome,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool
  ) -> LifecycleAarch64TrapBoundaryOutcome {
    switch outcome {
    case .dispatched(.terminateBadOrigin):
      return .badSystemCallOriginTermination(
        lifecycle.terminateForBadSystemCallOrigin(
          faulting: token, resources: resources, jobs: &jobs,
          alreadyAtSafePoint: alreadyAtSafePoint))
    case .dispatched(let dispatch): return .systemCall(dispatch)
    case .invalidMachineEvidence: return .invalidSystemCallMachineEvidence
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  @inline(__always)
  private static func x64SystemCallBoundaryOutcome(
    _ outcome: LifecycleImageBoundX64SystemCallOutcome,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool
  ) -> LifecycleX64TrapBoundaryOutcome {
    switch outcome {
    case .dispatched(.terminateBadOrigin):
      return .badSystemCallOriginTermination(
        lifecycle.terminateForBadSystemCallOrigin(
          faulting: token, resources: resources, jobs: &jobs,
          alreadyAtSafePoint: alreadyAtSafePoint))
    case .dispatched(let dispatch): return .systemCall(dispatch)
    case .invalidMachineEvidence: return .invalidSystemCallMachineEvidence
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  @inline(__always)
  private static func rv64SystemCallBoundaryOutcome(
    _ outcome: LifecycleImageBoundRv64SystemCallOutcome,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool
  ) -> LifecycleRv64TrapBoundaryOutcome {
    switch outcome {
    case .dispatched(.terminateBadOrigin):
      return .badSystemCallOriginTermination(
        lifecycle.terminateForBadSystemCallOrigin(
          faulting: token, resources: resources, jobs: &jobs,
          alreadyAtSafePoint: alreadyAtSafePoint))
    case .dispatched(let dispatch): return .systemCall(dispatch)
    case .invalidMachineEvidence: return .invalidSystemCallMachineEvidence
    case .imageAssociationUnavailable: return .imageAssociationUnavailable
    }
  }

  /// Enter one complete aarch64 trap boundary. This is the production shape
  /// of TA-102, TA-104 and TA-105 together: architectural evidence, TIR
  /// lookup, memory ownership, exception routing and lazy-vector ownership are
  /// first adjudicated by the image-bound trap entry; only when that entry
  /// classifies the same pinned frame as a system call does this boundary
  /// dispatch it through the live process's LibTessera interval. The system
  /// call classification therefore cannot leak to a caller that might forget
  /// provider dispatch or apply it to a different process/frame. A dispatcher
  /// bad-origin verdict is consumed immediately as section 11.5 crash death:
  /// the trapping thread is never resumed and the outcome carries the exact
  /// death claim or its fail-closed ownership refusal.
  ///
  /// `frame` is mutable because a resumable system call writes its result
  /// registers. It is borrowed immutably for the initial architecture pass;
  /// that pass does not project capture storage for a system call, so the
  /// same pinned allocation remains the only evidence source when dispatch
  /// runs. Every non-system-call parameter and callback contract is exactly
  /// that of `deliverAarch64Trap`; every system-call parameter is exactly
  /// that of `dispatchAarch64SystemCall`.
  // Invariant: the architecture entry runs at most once. The provider and its
  // observer hooks run only after that entry returns exact system-call
  // classification for the same pinned frame and after the generationed
  // running-thread/object-identity proof; no frame is dispatched twice.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverAarch64TrapWithSystemCalls<P: CallProvider>(
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome,
    faultAddress: UInt64,
    exceptionLink: UInt64,
    copyFaults: ArmExpectedUserCopyFaults,
    translationControl: UInt64,
    probeRecovery: ArmProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleAarch64TrapBoundaryOutcome {
    let trapped = unsafe deliverAarch64Trap(
      slot: slot, syndrome: syndrome, faultAddress: faultAddress,
      exceptionLink: exceptionLink, copyFaults: copyFaults,
      translationControl: translationControl, probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      extendedVectorScheduler: extendedVectorScheduler,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.aarch64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.aarch64SystemCallBoundaryOutcome(
      dispatchAarch64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, provider: &provider,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// The observed form of `deliverAarch64TrapWithSystemCalls`, preserving the
  /// exact provider observer hooks when a system call is dispatched.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverAarch64TrapWithSystemCalls<P: CallProvider, O: CallObserver>(
    slot: ArmExceptionVectorSlot,
    syndrome: ArmExceptionSyndrome,
    faultAddress: UInt64,
    exceptionLink: UInt64,
    copyFaults: ArmExpectedUserCopyFaults,
    translationControl: UInt64,
    probeRecovery: ArmProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleAarch64TrapBoundaryOutcome {
    let trapped = unsafe deliverAarch64Trap(
      slot: slot, syndrome: syndrome, faultAddress: faultAddress,
      exceptionLink: exceptionLink, copyFaults: copyFaults,
      translationControl: translationControl, probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      extendedVectorScheduler: extendedVectorScheduler,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.aarch64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.aarch64SystemCallBoundaryOutcome(
      dispatchAarch64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, provider: &provider, observer: &observer,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// Enter one complete x64 trap boundary with system-call dispatch consumed
  /// in the same serialized edge. The syscall frame's rcx/return-RIP hardware
  /// invariant is proved only inside TA-105's dispatch half, so a result of
  /// `invalidSystemCallMachineEvidence` is distinct from the architecture
  /// entry's own malformed-evidence outcome. A proven bad origin is consumed
  /// as crash death before this boundary returns rather than left as a
  /// resumable dispatcher verdict.
  // Invariant: the architecture entry runs at most once. The provider and its
  // observer hooks run only after exact system-call classification of the
  // same pinned frame and after the generationed running-thread/object-
  // identity proof; no frame is dispatched twice.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverX64TrapWithSystemCalls<P: CallProvider>(
    vector: UInt64,
    errorCode: UInt64,
    faultAddress: UInt64,
    instructionPointer: UInt64,
    fromUser: Bool,
    xfdError: UInt64 = 0,
    probeRecovery: X64ProbeTrapRecovery? = nil,
    copyFaults: X64ExpectedUserCopyFaults,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleX64TrapBoundaryOutcome {
    let trapped = unsafe deliverX64Trap(
      vector: vector, errorCode: errorCode, faultAddress: faultAddress,
      instructionPointer: instructionPointer, fromUser: fromUser,
      xfdError: xfdError, probeRecovery: probeRecovery, copyFaults: copyFaults,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      x64FSBase: x64FSBase, x64State: x64State,
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      extendedVectorScheduler: extendedVectorScheduler,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.x64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.x64SystemCallBoundaryOutcome(
      dispatchX64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, provider: &provider,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// The observed form of `deliverX64TrapWithSystemCalls`.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverX64TrapWithSystemCalls<P: CallProvider, O: CallObserver>(
    vector: UInt64,
    errorCode: UInt64,
    faultAddress: UInt64,
    instructionPointer: UInt64,
    fromUser: Bool,
    xfdError: UInt64 = 0,
    probeRecovery: X64ProbeTrapRecovery? = nil,
    copyFaults: X64ExpectedUserCopyFaults,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleX64TrapBoundaryOutcome {
    let trapped = unsafe deliverX64Trap(
      vector: vector, errorCode: errorCode, faultAddress: faultAddress,
      instructionPointer: instructionPointer, fromUser: fromUser,
      xfdError: xfdError, probeRecovery: probeRecovery, copyFaults: copyFaults,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      x64FSBase: x64FSBase, x64State: x64State,
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      extendedVectorScheduler: extendedVectorScheduler,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.x64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.x64SystemCallBoundaryOutcome(
      dispatchX64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, provider: &provider, observer: &observer,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// Enter one complete rv64 trap boundary with system-call dispatch consumed
  /// in the same serialized edge. `registerStorage` has two mutually exclusive
  /// uses: exception capture scratch on non-system-call outcomes and the
  /// x0-through-x31 adaptation storage of an ecall. The architecture outcome
  /// selects at most one of those uses for any one trap. A proven bad origin
  /// is consumed as crash death before this boundary returns rather than left
  /// as a resumable dispatcher verdict.
  // Invariant: the architecture entry runs at most once. The provider and its
  // observer hooks run only after exact system-call classification of the
  // same pinned frame and after the generationed running-thread/object-
  // identity proof; no frame is dispatched twice.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverRv64TrapWithSystemCalls<P: CallProvider>(
    cause: RvTrapCause,
    trapValue: UInt64,
    exceptionPC: UInt64,
    fromUser: Bool,
    copyFaults: RvExpectedUserCopyFaults,
    leaf: UInt64?,
    shadowStackInstruction: Bool = false,
    probeRecovery: RvProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleRv64TrapBoundaryOutcome {
    let trapped = unsafe deliverRv64Trap(
      cause: cause, trapValue: trapValue, exceptionPC: exceptionPC,
      fromUser: fromUser, copyFaults: copyFaults, leaf: leaf,
      shadowStackInstruction: shadowStackInstruction,
      probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.rv64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.rv64SystemCallBoundaryOutcome(
      dispatchRv64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, registerStorage: registerStorage,
        provider: &provider,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// The observed form of `deliverRv64TrapWithSystemCalls`.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverRv64TrapWithSystemCalls<P: CallProvider, O: CallObserver>(
    cause: RvTrapCause,
    trapValue: UInt64,
    exceptionPC: UInt64,
    fromUser: Bool,
    copyFaults: RvExpectedUserCopyFaults,
    leaf: UInt64?,
    shadowStackInstruction: Bool = false,
    probeRecovery: RvProbeTrapRecovery? = nil,
    directFaultingAddress: UInt64,
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    frame: UnsafeMutableRawBufferPointer,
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
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleRv64TrapBoundaryOutcome {
    let trapped = unsafe deliverRv64Trap(
      cause: cause, trapValue: trapValue, exceptionPC: exceptionPC,
      fromUser: fromUser, copyFaults: copyFaults, leaf: leaf,
      shadowStackInstruction: shadowStackInstruction,
      probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      lifecycle: &lifecycle, faulting: token,
      frame: UnsafeRawBufferPointer(frame),
      registerStorage: registerStorage, backtraceStorage: backtraceStorage,
      jobs: &jobs, systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid, processKoid: processKoid, resources: resources,
      readWord: readWord, handlePageFault: handlePageFault,
      sendExceptionCrashReport: sendExceptionCrashReport,
      deliver: deliver, recordExceptionCrashReport: recordExceptionCrashReport,
      sendBackingCrashReport: sendBackingCrashReport,
      recordBackingCrashReport: recordBackingCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    if let outcome = Self.rv64BoundaryOutcome(trapped) { return outcome }
    guard Self.validSystemCallExecution(
      lifecycle: lifecycle, faulting: token, threadKoid: threadKoid,
      processKoid: processKoid)
    else { return .invalidSystemCallMachineEvidence }
    return unsafe Self.rv64SystemCallBoundaryOutcome(
      dispatchRv64SystemCall(
        frame: frame, process: processKoid, userRange: userRange,
        scratch: scratch, registerStorage: registerStorage,
        provider: &provider, observer: &observer,
        diagnostics: diagnostics, cpu: cpu, at: at),
      lifecycle: &lifecycle, faulting: token, resources: resources,
      jobs: &jobs, alreadyAtSafePoint: alreadyAtSafePoint)
  }
}
