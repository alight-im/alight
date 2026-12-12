/// Final outcome of routing one synchronous exception through the execution
/// lifecycle. Every accepted route is exact execution state: resume leaves
/// ownership unchanged, handler-directed thread termination ends the faulting
/// thread at its current trap boundary, and an unhandled fault claims the
/// process as `.crashed` before any termination effects can begin.
public enum ProcessExceptionDeliveryOutcome: Equatable, Sendable {
  /// A lane resumed the faulting thread. The channel identifies the lane
  /// whose reply won; no thread or process execution state was mutated.
  case threadResumed(channel: UInt64)
  /// A lane chose thread termination. The thread ended immediately at the
  /// synchronous trap boundary. `processTermination` is present only when
  /// removing that member made it the process's last live thread and therefore
  /// produced the ordinary `.lastThreadExited` process death.
  case threadTerminated(channel: UInt64, processTermination: ProcessTerminationEffects?)
  /// An independent thread/process/job stop ended the exception wait before
  /// the handler answered. Routing stops without crash recording or a second
  /// death claim; completion of the thread end belongs to that independent
  /// stop edge. The channel identifies the lane whose offer was interrupted.
  case threadStopped(channel: UInt64)
  /// No lane handled the fault. The process reporter and system crash-record
  /// edges ran first, then crash won the process death claim and condemned
  /// every active member in the same serialized composition.
  case processTerminated(
    effects: ProcessTerminationEffects,
    sweep: ThreadStopSweep,
    crashReportRecorded: Bool
  )
  /// Process death was claimed before exception routing began. Resuming or
  /// killing individual members through a late exception route cannot be
  /// allowed to race the earlier death claimant, so no lane is offered.
  case processAlreadyTerminated
  /// The generationed token does not name the execution slot that trapped.
  case invalidToken
  /// The token is live but not running. Suspended, stopping and ended threads
  /// cannot newly produce a synchronous user fault at this boundary.
  case invalidFaultingState
  /// The process's immutable job is absent from the supplied job table. This
  /// is composition corruption rather than a user exception outcome because a
  /// live process must keep its job populated until termination accounting.
  case inconsistentJobMembership
  /// The capture evidence cannot form even a minimal routable message. The
  /// exact frame-capture terminator is preserved in the capture-delivery
  /// result that uses this outcome.
  case invalidExceptionEvidence
  /// Serialized state changed in a way this composition proves impossible.
  /// This is machine-integrity evidence, not a user-visible refusal.
  case inconsistentTerminationState
}

/// Delivery outcome together with the exact backtrace-capture terminator.
/// The capture metadata is kept outside the user-visible exception message:
/// malformed or truncated frame evidence must be visible to kernel crash
/// diagnostics without becoming part of the register/backtrace payload a
/// handler receives.
public struct ProcessExceptionCaptureDelivery: Equatable, Sendable {
  public let outcome: ProcessExceptionDeliveryOutcome
  public let backtraceCapture: FrameBacktraceCapture

  public init(
    outcome: ProcessExceptionDeliveryOutcome,
    backtraceCapture: FrameBacktraceCapture
  ) {
    self.outcome = outcome
    self.backtraceCapture = backtraceCapture
  }
}

extension ProcessExecutionLifecycle {
  /// Route an already captured synchronous fault through the exact lanes owned
  /// by this process: first the faulting thread generation's lane, then the
  /// live process lane, then every ancestor job lane nearest-first, then the
  /// system crash handler. The job lanes are streamed from `JobTable`; no
  /// variable-depth ancestry scratch copy or allocation is needed on the trap
  /// path.
  ///
  /// `deliver` owns IPC send/reply semantics and must copy any register or
  /// backtrace bytes it retains: the message borrows pinned trap storage only
  /// for this routing walk. It must not reenter this lifecycle. Returning
  /// `.unavailable` offers the next lane; `.resumeThread` and
  /// `.terminateThread` end routing immediately. `.waitStopped` also ends
  /// routing immediately but performs no lifecycle mutation here: it is the
  /// interruption of the wait by an independent stop owner, never the
  /// handler's terminate-thread answer.
  ///
  /// Handler-directed thread termination is immediate because the faulting
  /// thread is already stopped at the trap boundary. If no lane handles the
  /// fault, `sendCrashReport` is offered first for the process-registered
  /// reporter composition, then `recordCrashReport` records the system crash
  /// report, and only then does the process death claim begin. Both callbacks
  /// must not reenter this lifecycle. Report failure must not leave a crashed
  /// process alive. The crash sweep treats the faulting thread itself as
  /// already at a safe point and combines that evidence with the caller's
  /// architecture/freeze evidence for every other member.
  public mutating func deliverException(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    resources: ProcessResourceSummary,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionDeliveryOutcome {
    // The channel-only form is lane-typed delivery with the lane evidence
    // dropped. Zero subject koids never leave this adapter: no lane value is
    // published, so no canonical-offer validation depends on them.
    deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: 0,
      processKoid: 0,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: { channel, _, laneMessage in deliver(channel, laneMessage) },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// Route one captured synchronous fault exactly as `deliverException` does,
  /// while telling the delivery closure which public lane each attempt is.
  /// `threadKoid` and `processKoid` are the object owner's nonzero identities
  /// of the faulting thread and this process; they become the exact lane
  /// subjects a public `TarwinException/offer` must name, and job-lane
  /// subjects are streamed from the job table rather than restated. The
  /// routing order, ownership proofs, termination effects and crash-report
  /// ordering are unchanged: this is the same trap boundary with the lane
  /// facts a canonical-offer sender needs.
  public mutating func deliverExceptionLanes(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionDeliveryOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    // The lifecycle owns the exact ISA of the admitted thread. A register
    // payload of any other shape cannot be interpreted safely by a handler,
    // so it is malformed trap evidence rather than an exception to escalate.
    guard ExceptionRegisterSnapshotShape.validate(isa: snapshot.isa, words: message.registers) else {
      return .invalidExceptionEvidence
    }
    guard let threadChannel = threadExceptionChannel(of: token) else {
      return .inconsistentTerminationState
    }
    guard jobs.contains(job) else { return .inconsistentJobMembership }

    let owningJob = job
    // Zero is the absence sentinel in fixed execution state. It must become
    // route absence before the router's optional-channel composition, not a
    // delivery attempt to object identifier zero.
    let threadLane: UInt64? = threadChannel == 0 ? nil : threadChannel
    let processLane: UInt64? = processExceptionChannel == 0 ? nil : processExceptionChannel
    let resolution = ExceptionRouter.routeLanes(
      message,
      threadChannel: threadLane,
      threadKoid: threadKoid,
      processChannel: processLane,
      processKoid: processKoid,
      jobTable: jobs,
      owningJob: owningJob,
      systemCrashHandler: systemCrashHandler,
      deliver: deliver)

    switch resolution {
    case .threadResumed(let channel):
      return .threadResumed(channel: channel)
    case .threadStopped(let channel):
      return .threadStopped(channel: channel)
    case .threadTerminated(let channel):
      switch endThreadAtException(token, resources: resources, jobs: &jobs) {
      case .ended(_, let termination):
        return .threadTerminated(channel: channel, processTermination: termination)
      case .invalidToken, .badState, .alreadyStopping, .alreadyEnded,
        .inconsistentProcessMembership, .inconsistentThreadAccounting,
        .inconsistentRealtimeAccounting:
        return .inconsistentTerminationState
      }
    case .processTerminated(let recordCrash):
      var crashReportRecorded = false
      if recordCrash {
        // LibTessera crash reporters receive their process-local report
        // before the system crash record; neither write may veto or delay
        // the death claim that follows.
        sendCrashReport(message)
        crashReportRecorded = recordCrashReport(message)
      }
      let claim = terminate(
        .crashed,
        terminationCode: Int64(message.runtimeCode ?? 0),
        resources: resources,
        jobs: &jobs,
        alreadyAtSafePoint: { candidate in
          candidate == token || alreadyAtSafePoint(candidate)
        })
      switch claim {
      case .claimed(let effects, let sweep):
        return .processTerminated(
          effects: effects, sweep: sweep,
          crashReportRecorded: crashReportRecorded)
      case .alreadyTerminated, .unauthorized, .invalidCause,
        .inconsistentProcessMembership, .inconsistentRealtimeAccounting:
        return .inconsistentTerminationState
      }
    }
  }

  /// Capture and route one synchronous fault whose machine evidence is
  /// produced only after execution ownership has been validated. This is the
  /// composition seam used when canonical registers live in a private
  /// architecture trap allocation: the lifecycle first proves that the process
  /// is live, the token names this generation and the thread is running, then
  /// invokes `captureEvidence` with the admitted thread's ISA and thread
  /// pointer. The closure must not reenter this lifecycle and must return
  /// evidence borrowing only
  /// caller-pinned storage that remains valid for the routing walk.
  ///
  /// Nil means machine evidence was malformed before capture could begin (for
  /// example a short or misaligned trap allocation); no lane is offered and
  /// the capture terminator is `.captureNotAttempted`. A nonnil result keeps
  /// the capture implementation's own terminator and malformed-message
  /// outcome exactly.
  @unsafe public mutating func captureAndDeliverException(
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    resources: ProcessResourceSummary,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    captureEvidence: (TaskISA, UInt64) -> ExceptionCaptureResult?
  ) -> ProcessExceptionCaptureDelivery {
    // The channel-only form is lane-typed capture delivery with the lane
    // evidence dropped; zero subject koids never leave this adapter.
    captureAndDeliverExceptionLanes(
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: 0,
      processKoid: 0,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: { channel, _, laneMessage in deliver(channel, laneMessage) },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint,
      captureEvidence: captureEvidence)
  }

  /// Capture and route one synchronous fault through the lane-typed seam,
  /// exactly as `captureAndDeliverException` but with the public lane facts
  /// of `deliverExceptionLanes` reaching the delivery closure. The capture
  /// contract is unchanged: machine evidence is produced only after execution
  /// ownership has been validated, and the lane subjects use the object
  /// owner's nonzero thread and process identities.
  @unsafe public mutating func captureAndDeliverExceptionLanes(
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    captureEvidence: (TaskISA, UInt64) -> ExceptionCaptureResult?
  ) -> ProcessExceptionCaptureDelivery {
    // Process death is the wider ownership edge and therefore precedes even
    // trap-frame memory reads. A late route must not inspect memory or offer
    // lanes for a process whose first claimant has already won.
    guard !isTerminated else {
      return ProcessExceptionCaptureDelivery(
        outcome: .processAlreadyTerminated,
        backtraceCapture: FrameBacktraceCapture(
          frameCount: 0, termination: .captureNotAttempted))
    }
    guard let snapshot = threadSnapshot(of: token) else {
      return ProcessExceptionCaptureDelivery(
        outcome: .invalidToken,
        backtraceCapture: FrameBacktraceCapture(
          frameCount: 0, termination: .captureNotAttempted))
    }
    guard snapshot.phase == .running else {
      return ProcessExceptionCaptureDelivery(
        outcome: .invalidFaultingState,
        backtraceCapture: FrameBacktraceCapture(
          frameCount: 0, termination: .captureNotAttempted))
    }
    guard let captured = captureEvidence(snapshot.isa, snapshot.threadPointer) else {
      return ProcessExceptionCaptureDelivery(
        outcome: .invalidExceptionEvidence,
        backtraceCapture: FrameBacktraceCapture(
          frameCount: 0, termination: .captureNotAttempted))
    }
    guard let message = captured.message else {
      return ProcessExceptionCaptureDelivery(
        outcome: .invalidExceptionEvidence,
        backtraceCapture: captured.backtraceCapture)
    }
    let outcome = deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
    return ProcessExceptionCaptureDelivery(
      outcome: outcome,
      backtraceCapture: captured.backtraceCapture)
  }

  /// Capture and route one synchronous fault in the owning process's exact
  /// execution context. The ISA is taken from the admitted thread contract,
  /// never from the host architecture or caller preference. `readWord` must be
  /// the memory owner's fault-safe exact word read for this process.
  ///
  /// The returned capture terminator is preserved even when the evidence
  /// cannot form a routable message. Successful routing borrows `registers`
  /// and `backtraceStorage` only for the routing walk; the channel
  /// implementation remains responsible for copying bytes it sends or retains.
  @unsafe public mutating func captureAndDeliverException(
    faulting token: ThreadExecutionToken,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    interruptedPC: UInt64,
    framePointer: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionCaptureDelivery {
    captureAndDeliverException(
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint,
      captureEvidence: { isa, _ in
        unsafe ExceptionCapture.capture(
          isa: isa,
          kind: kind,
          faultingAddress: faultingAddress,
          interruptedPC: interruptedPC,
          framePointer: framePointer,
          registers: registers,
          backtraceStorage: backtraceStorage,
          readWord: readWord)
      })
  }

  /// Capture and route one synchronous fault in the owning process's exact
  /// execution context with lane-typed delivery. The ISA is taken from the
  /// admitted thread contract, never from the host architecture or caller
  /// preference, and the capture contract is that of the channel-only form.
  @unsafe public mutating func captureAndDeliverExceptionLanes(
    faulting token: ThreadExecutionToken,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    interruptedPC: UInt64,
    framePointer: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionCaptureDelivery {
    captureAndDeliverExceptionLanes(
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint,
      captureEvidence: { isa, _ in
        unsafe ExceptionCapture.capture(
          isa: isa,
          kind: kind,
          faultingAddress: faultingAddress,
          interruptedPC: interruptedPC,
          framePointer: framePointer,
          registers: registers,
          backtraceStorage: backtraceStorage,
          readWord: readWord)
      })
  }
}
