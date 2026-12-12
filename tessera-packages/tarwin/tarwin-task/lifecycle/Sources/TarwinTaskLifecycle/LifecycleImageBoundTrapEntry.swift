import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinSched
import TarwinTaskCore

/// Result of one image-bound aarch64 trap entry. `entered` is the exact
/// architecture composition outcome for non-vector evidence;
/// `extendedVectorFirstUse` is the consumed task/scheduler ownership outcome
/// of an SVE or SME first-use trap; `imageAssociationUnavailable` means the
/// trap-site evidence the projection needed could not be resolved to a live
/// lifecycle generation and the entry must not be trusted as an ordinary
/// fault result.
public enum LifecycleImageBoundAarch64TrapOutcome: Equatable, Sendable {
  case entered(LifecycleArchitectureTrapComposition.Aarch64Outcome)
  case extendedVectorFirstUse(LifecycleExtendedVectorFirstUseOutcome)
  case imageAssociationUnavailable
}

/// Result of one image-bound x64 trap entry. As on aarch64, AMX/XFD
/// first-use evidence is consumed before this result exists rather than left
/// for a second trap-dispatch stage.
public enum LifecycleImageBoundX64TrapOutcome: Equatable, Sendable {
  case entered(LifecycleArchitectureTrapComposition.X64Outcome)
  case extendedVectorFirstUse(LifecycleExtendedVectorFirstUseOutcome)
  case imageAssociationUnavailable
}

/// Result of one image-bound rv64 trap entry.
public enum LifecycleImageBoundRv64TrapOutcome: Equatable, Sendable {
  case entered(LifecycleArchitectureTrapComposition.Rv64Outcome)
  case imageAssociationUnavailable
}

extension TaskLifecycleRegistry {
  /// Compose one aarch64 trap entry with trap-site evidence resolved through
  /// the exact live lifecycle generation of the faulting process rather than
  /// a caller-supplied closure. `processKoid` is both the exception-routing
  /// subject and the image-table owner; the two cannot diverge because this
  /// boundary never takes them as independent inputs.
  ///
  /// The lookup is lazy: system calls, interrupts, probes, copy fixups,
  /// vector first-use traps, kernel evidence and memory faults never enter
  /// the lifecycle gate for image evidence, because only the user-fault
  /// projection of an eligible instruction trap consumes `.tirtrap` state.
  /// A lookup that finds no live association is composition evidence, not a
  /// negative trap-site answer: if it happens, the whole entry outcome is
  /// `imageAssociationUnavailable` even though the composition ran, because
  /// the projection's TIR answer was unreliable. Any delivery the composition
  /// already performed in that case reached only lanes of a process whose
  /// generation has ended or whose composition is corrupt; for a dead
  /// generation the death claimant's teardown ordering is unaffected, and
  /// for a live but unbound process the fail-closed report is the only
  /// honest evidence the entry can produce. `extendedVectorScheduler` is the
  /// current CPU's serialized lazy-unit first-use edge, normally
  /// `KernelScheduler.extendedVectorFirstUse`; it is consumed inside this
  /// entry when the architecture composition proves SVE or SME first-use
  /// evidence, so callers never republish that evidence a second time. Every
  /// other parameter, pinning contract and callback contract is exactly that
  /// of `LifecycleArchitectureTrapComposition.deliverAarch64`.
  // Invariant: the architecture composition is entered at most once and the
  // lookup closure is invoked only inside its projection, before capture,
  // memory-owner or delivery work of the non-memory path. The scheduler edge
  // is entered at most once and only after the frame-evidence proof and
  // memory-fault precedence of the architecture composition.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverAarch64Trap(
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleImageBoundAarch64TrapOutcome {
    var unavailable = false
    let outcome = unsafe LifecycleArchitectureTrapComposition.deliverAarch64(
      slot: slot,
      syndrome: syndrome,
      faultAddress: faultAddress,
      exceptionLink: exceptionLink,
      copyFaults: copyFaults,
      translationControl: translationControl,
      probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      trapCodeAt: { pc in
      switch unsafe imageTrapCode(at: pc, process: processKoid) {
      case .trap(let code): return code
      case .notTrapSite: return nil
      case .unavailable:
        unavailable = true
        return nil
      }
    },
      lifecycle: &lifecycle,
      faulting: token,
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
    if unavailable { return .imageAssociationUnavailable }
    if case .enableExtendedVector(let trap) = outcome {
      return .extendedVectorFirstUse(
        lifecycle.aarch64ExtendedVectorFirstUse(
          trap, of: token, threadKoid: threadKoid,
          scheduler: extendedVectorScheduler))
    }
    return .entered(outcome)
  }

  /// Compose one x64 trap entry with trap-site evidence resolved through the
  /// exact live lifecycle generation of the faulting process. The laziness,
  /// unavailability and pinning contracts are those of
  /// `deliverAarch64Trap`; every other parameter is exactly that of
  /// `LifecycleArchitectureTrapComposition.deliverX64`. The x64 scheduler
  /// edge is consumed inside this entry only for proved AMX/XFD evidence.
  // Invariant: the architecture composition is entered at most once and the
  // lookup closure is invoked only inside its projection. The scheduler edge
  // is entered at most once and only after frame-evidence proof and
  // memory-fault precedence.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverX64Trap(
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
    extendedVectorScheduler: (TarwinSched.ExtendedVectorUnit, UInt64) -> SchedulerExtendedVectorTrap,
    recordBackingCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleImageBoundX64TrapOutcome {
    var unavailable = false
    let outcome = unsafe LifecycleArchitectureTrapComposition.deliverX64(
      vector: vector,
      errorCode: errorCode,
      faultAddress: faultAddress,
      instructionPointer: instructionPointer,
      fromUser: fromUser,
      xfdError: xfdError,
      probeRecovery: probeRecovery,
      copyFaults: copyFaults,
      directFaultingAddress: directFaultingAddress,
      trapCodeAt: { pc in
      switch unsafe imageTrapCode(at: pc, process: processKoid) {
      case .trap(let code): return code
      case .notTrapSite: return nil
      case .unavailable:
        unavailable = true
        return nil
      }
    },
      lifecycle: &lifecycle,
      faulting: token,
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
    if unavailable { return .imageAssociationUnavailable }
    if case .enableExtendedVector(let trap) = outcome {
      return .extendedVectorFirstUse(
        lifecycle.x64ExtendedVectorFirstUse(
          trap, of: token, threadKoid: threadKoid,
          scheduler: extendedVectorScheduler))
    }
    return .entered(outcome)
  }

  /// Compose one rv64 trap entry with trap-site evidence resolved through the
  /// exact live lifecycle generation of the faulting process. The laziness,
  /// unavailability and pinning contracts are those of
  /// `deliverAarch64Trap`; every other parameter is exactly that of
  /// `LifecycleArchitectureTrapComposition.deliverRv64`.
  // Invariant: the architecture composition is entered at most once and the
  // lookup closure is invoked only inside its projection.
  @_semantics("tarwin.context.any")
  @unsafe public func deliverRv64Trap(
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
  ) -> LifecycleImageBoundRv64TrapOutcome {
    var unavailable = false
    let outcome = unsafe LifecycleArchitectureTrapComposition.deliverRv64(
      cause: cause,
      trapValue: trapValue,
      exceptionPC: exceptionPC,
      fromUser: fromUser,
      copyFaults: copyFaults,
      leaf: leaf,
      shadowStackInstruction: shadowStackInstruction,
      probeRecovery: probeRecovery,
      directFaultingAddress: directFaultingAddress,
      trapCodeAt: { pc in
      switch unsafe imageTrapCode(at: pc, process: processKoid) {
      case .trap(let code): return code
      case .notTrapSite: return nil
      case .unavailable:
        unavailable = true
        return nil
      }
    },
      lifecycle: &lifecycle,
      faulting: token,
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
    if unavailable { return .imageAssociationUnavailable }
    return .entered(outcome)
  }
}
