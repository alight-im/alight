import TarwinMM
import TarwinTaskCore

/// End-to-end trap composition of one validated memory fault. TA-089 owns
/// architecture conversion and outcome-consistency projection; this type owns
/// the ordering around them: protection-key terminal evidence bypasses demand
/// paging exactly once, ordinary faults enter the memory owner exactly once,
/// and only the projected terminal action reaches publication, copy fixup,
/// waiting, panic, exception lanes or backing-failure termination.
///
/// The memory owner remains the resolution authority through `handlePageFault`.
/// Trap-frame projection and user-frame reads happen only for a terminal user
/// exception or backing failure, never for publication, retry or copy-fixup
/// outcomes. Kernel-origin outcomes therefore cannot cause user exception
/// capture even if the caller supplied a valid user-looking frame.
@safe
public enum LifecycleMemoryFaultTrapComposition {
  /// Final action of memory-fault trap composition. Non-exception memory
  /// outcomes are passed through without reinterpretation. Exception delivery
  /// keeps the core capture terminator and routing/death outcome; backing
  /// failure keeps its distinct terminal outcome and capture terminator.
  public enum Outcome: Equatable, Sendable {
    case publish(PageFaultPublication)
    case copyFault(resumePC: UInt64, exception: PageFaultException)
    case waitForMemory
    case kernelPanic(KernelPageFaultPanic)
    case exception(ProcessExceptionCaptureDelivery)
    case backingFailure(
      outcome: ProcessBackingFailureTerminationOutcome,
      backtraceCapture: FrameBacktraceCapture)
    case invalidBackingFailureEvidence(FrameBacktraceCapture)
    case invalidToken
    case invalidMachineEvidence
  }

  /// Resolve one fault through the memory owner and project the exact owner
  /// outcome. Protection-key denial uses its already-terminal outcome without
  /// calling `handlePageFault`; every other validated fault enters the owner
  /// exactly once. The returned decision is the consistency projection of
  /// TA-089 and no user exception capture has yet occurred.
  @_semantics("tarwin.context.any")
  public static func resolve(
    fault: LifecycleMemoryFaultTranslation.Fault,
    faulting token: ThreadExecutionToken,
    lifecycle: borrowing ProcessExecutionLifecycle,
    handlePageFault: (PageFault) -> PageFaultOutcome
  ) -> LifecycleMemoryFaultOutcomeProjection.Decision {
    let outcome = fault.terminalOutcomeIfProtectionKeyDenied()
      ?? handlePageFault(fault.pageFault)
    return LifecycleMemoryFaultOutcomeProjection.project(
      outcome: outcome,
      fault: fault,
      faulting: token,
      lifecycle: lifecycle)
  }

  /// Resolve and perform one memory fault at the trap boundary. A terminal
  /// synchronous exception uses the pinned architecture trap frame through
  /// `LifecycleExceptionRegisterProjection.captureAndDeliverLanes`; a terminal
  /// backing failure uses the public-vector backing-failure capture and then
  /// `terminateForBackingFailure`. Publication, waiting, copy fixup and panic
  /// return before either frame projection or user-frame-memory reads.
  ///
  /// `frame`, `registerStorage` and `backtraceStorage` must remain pinned for
  /// the whole routing or termination walk. Every callback must obey the core
  /// lifecycle non-reentrancy contract and copy evidence it retains.
  // Invariant: the memory-owner closure is invoked at most once, after the
  // validated protection-key preterminal check. Exception/backing capture is
  // selected only from the consistency-projected terminal memory outcome and
  // is serialized through the owning process lifecycle.
  @_semantics("tarwin.context.any")
  @unsafe public static func resolveAndDeliver(
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    fault: LifecycleMemoryFaultTranslation.Fault,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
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
  ) -> Outcome {
    let decision = resolve(
      fault: fault,
      faulting: token,
      lifecycle: lifecycle,
      handlePageFault: handlePageFault)

    switch decision {
    case .publish(let publication):
      return .publish(publication)
    case .copyFault(let resumePC, let exception):
      return .copyFault(resumePC: resumePC, exception: exception)
    case .waitForMemory:
      return .waitForMemory
    case .kernelPanic(let panic):
      return .kernelPanic(panic)
    case .invalidToken:
      return .invalidToken
    case .invalidMachineEvidence:
      return .invalidMachineEvidence
    case .synchronousFault(let kind):
      let delivered = unsafe LifecycleExceptionRegisterProjection.captureAndDeliverLanes(
        lifecycle: &lifecycle,
        faulting: token,
        kind: kind,
        faultingAddress: fault.pageFault.address,
        frame: frame,
        x64FSBase: x64FSBase,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        systemCrashHandler: systemCrashHandler,
        threadKoid: threadKoid,
        processKoid: processKoid,
        resources: resources,
        readWord: readWord,
        sendCrashReport: sendExceptionCrashReport,
        deliver: deliver,
        recordCrashReport: recordExceptionCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .exception(delivered)
    case .backingFailure:
      switch unsafe LifecyclePublicCrashRegisterCollection.captureAndTerminateBackingFailure(
        lifecycle: &lifecycle,
        faulting: token,
        faultingAddress: fault.pageFault.address,
        frame: frame,
        x64FSBase: x64FSBase,
        x64State: x64State,
        registerStorage: registerStorage,
        backtraceStorage: backtraceStorage,
        jobs: &jobs,
        resources: resources,
        readWord: readWord,
        sendCrashReport: sendBackingCrashReport,
        recordCrashReport: recordBackingCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      {
      case .terminated(let outcome, let capture):
        return .backingFailure(outcome: outcome, backtraceCapture: capture)
      case .invalidMachineEvidence(let capture):
        return .invalidBackingFailureEvidence(capture)
      }
    }
  }
}
