import TarwinMM
import TarwinTaskCore

/// Serialized trap composition behind `LifecycleUserExceptionProjection`.
/// The architecture projection decides whether user machine evidence is an
/// immediately routable synchronous fault or must first enter the memory
/// owner. This type performs that decision exactly once: non-memory faults go
/// directly to pinned-frame exception capture and lane routing, while memory
/// aborts require the validated memory-fault evidence of the same trap and
/// continue through `LifecycleMemoryFaultTrapComposition`.
///
/// `faultingAddress` is explicit machine evidence for a non-memory exception.
/// The architecture dispatcher owns whether that evidence is the faulting
/// data address, the interrupted instruction address or zero for the exact
/// vector it decoded; this composition never derives a second address from
/// registers or guesses one from the fault kind. Memory aborts ignore the
/// scalar because the converted `PageFault` already carries the exact fault
/// address whose consistency TA-089 checks.
@safe
public enum LifecycleUserExceptionTrapComposition {
  /// Final action of user-exception trap composition. Memory outcomes remain
  /// nested so publication, retry, copy fixup, panic, exception delivery and
  /// backing-failure termination cannot be confused with direct non-memory
  /// exception delivery.
  public enum Outcome: Equatable, Sendable {
    case synchronousFault(ProcessExceptionCaptureDelivery)
    case memoryFault(LifecycleMemoryFaultTrapComposition.Outcome)
    case invalidMachineEvidence
  }

  /// Perform one projected user exception at the trap boundary. Supplying
  /// memory-fault evidence for a direct synchronous fault, or omitting it for
  /// `.memoryOwnerRequired`, is contradictory machine evidence and returns
  /// before frame projection, memory resolution or user-frame reads. Valid
  /// inputs follow the exact capture, lane-routing, demand-paging and backing
  /// failure ordering of the two lifecycle boundaries they compose.
  ///
  /// `frame`, `registerStorage` and `backtraceStorage` must remain pinned for
  /// the whole routing or termination walk. Every callback must obey the core
  /// lifecycle non-reentrancy contract and copy evidence it retains.
  // Invariant: the decision selects at most one evidence path. The memory
  // owner closure is invoked only by the nested memory composition, after its
  // own validation, and direct exception capture receives no memory-fault
  // evidence that could make the trap's address authority ambiguous.
  @_semantics("tarwin.context.any")
  @unsafe public static func deliver(
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    decision: LifecycleUserExceptionProjection.Decision,
    memoryFault: LifecycleMemoryFaultTranslation.Fault?,
    faultingAddress: UInt64,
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
    switch decision {
    case .invalidMachineEvidence:
      return .invalidMachineEvidence
    case .synchronousFault(let kind):
      guard memoryFault == nil else { return .invalidMachineEvidence }
      let delivered = unsafe LifecycleExceptionRegisterProjection.captureAndDeliverLanes(
        lifecycle: &lifecycle,
        faulting: token,
        kind: kind,
        faultingAddress: faultingAddress,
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
      return .synchronousFault(delivered)
    case .memoryOwnerRequired:
      guard let memoryFault else { return .invalidMachineEvidence }
      let outcome = unsafe LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
        lifecycle: &lifecycle,
        faulting: token,
        fault: memoryFault,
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
  }
}
