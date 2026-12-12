/// Result of publishing one canonical crash report into a bounded transport.
/// The byte count in `.transportRefused` is evidence that serialization was
/// complete; it is not a partial-send count. Crash transports either copy the
/// complete borrowed message before returning or consume none of it.
public enum CrashReportTransportOutcome: Equatable, Sendable {
  /// The complete canonical report was accepted by the transport.
  case sent(byteCount: Int)
  /// Serialization succeeded, but the reporter channel was closed, full or
  /// otherwise unable to accept the complete event. LibTessera crash
  /// reporting is best-effort diagnostic evidence: this outcome never vetoes
  /// system crash recording or the death claim that follows.
  case transportRefused(byteCount: Int)
  /// The diagnostic register payload cannot become the public crash-register
  /// vector on this ISA. x64 producers must use the architecture collector's
  /// typed vector rather than relabeling trap-frame order.
  case diagnosticNotProjectable
  /// The canonical wire writer refused the evidence or output geometry before
  /// byte one. The exact codec issue is preserved rather than relabeled as a
  /// transport failure.
  case publicationRefused(CrashReportWireWriteIssue)
}

/// Synchronous composition of canonical `TarwinCrash/report` byte production
/// with bounded reporter-channel transport.
///
/// This edge deliberately stops at transport evidence. Process termination,
/// system crash recording and reporter lookup remain owned by execution,
/// diagnostic-storage and object/channel machinery respectively. The ordering
/// those owners already require is unchanged: a process-registered reporter is
/// offered its report before the system crash record, but neither diagnostic
/// edge may veto or delay the death claim.
///
/// The bytes passed to `transport` borrow `output` only for the duration of
/// the transport call. A production channel owner must copy or enqueue the
/// complete prefix before returning and must not sleep waiting for a reader;
/// false means definite refusal, never partial acceptance. Publication
/// refusal happens before byte one, so a short output buffer or unprojectable
/// register evidence cannot produce a truncated report that a transport might
/// mistake for a complete event.
public enum CrashReportTransportPublication {
  private static func finish(
    _ publication: CrashReportPublicationOutcome,
    output: UnsafeMutableRawBufferPointer,
    transport: (UnsafeRawBufferPointer) -> Bool
  ) -> CrashReportTransportOutcome {
    switch publication {
    case .written(let byteCount):
      let bytes = UnsafeRawBufferPointer(rebasing: output[0..<byteCount])
      return transport(bytes)
        ? .sent(byteCount: byteCount)
        : .transportRefused(byteCount: byteCount)
    case .diagnosticNotProjectable:
      return .diagnosticNotProjectable
    case .refused(let issue):
      return .publicationRefused(issue)
    }
  }

  /// Serialize and transport the crash report of one unhandled synchronous
  /// fault using an already collector-proved public register vector. The ISA
  /// must be the exact admitted thread ISA; mismatched vector evidence is a
  /// publication refusal before byte one and before transport entry.
  public static func send(
    message: ExceptionMessage,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    transport: (UnsafeRawBufferPointer) -> Bool
  ) -> CrashReportTransportOutcome {
    finish(
      CrashReportPublication.write(
        message: message,
        registers: vector,
        isa: isa,
        threadKoid: threadKoid,
        into: output),
      output: output,
      transport: transport)
  }

  /// Serialize and transport the crash report of one unhandled synchronous
  /// fault by projecting the diagnostic register payload where TA-086 defines
  /// that projection as total. x64 and malformed-width diagnostic evidence do
  /// not enter transport; producers with x64's collector vector use `send`.
  public static func sendProjectingDiagnostic(
    message: ExceptionMessage,
    isa: TaskISA,
    threadKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    transport: (UnsafeRawBufferPointer) -> Bool
  ) -> CrashReportTransportOutcome {
    finish(
      CrashReportPublication.writeProjectingDiagnostic(
        message: message,
        isa: isa,
        threadKoid: threadKoid,
        into: output),
      output: output,
      transport: transport)
  }

  /// Serialize and transport the public report of memory-owner-proved backing
  /// failure. The cause is fixed to `.memoryError`; this evidence never enters
  /// exception lanes and never acquires a TIR runtime diagnostic. The typed
  /// vector must belong to the faulting thread's admitted ISA.
  public static func sendBackingFailure(
    _ evidence: BackingFailureEvidence,
    isa: TaskISA,
    threadKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    transport: (UnsafeRawBufferPointer) -> Bool
  ) -> CrashReportTransportOutcome {
    finish(
      CrashReportPublication.writeBackingFailure(
        evidence,
        isa: isa,
        threadKoid: threadKoid,
        into: output),
      output: output,
      transport: transport)
  }
}

extension ProcessExecutionLifecycle {
  /// Route one captured synchronous fault exactly as `deliverExceptionLanes`,
  /// while the process-registered reporter edge is the canonical public
  /// crash-report publication of the same evidence. `sendReportBytes` is the
  /// bounded reporter-channel transport: it receives the complete borrowed
  /// report prefix only for the duration of its call and answers whether it
  /// copied that complete event. The transport edge must also carry the object
  /// owner's exact reporter resolution: this lifecycle type deliberately does
  /// not know channel handles or reporter registration state. Publication and
  /// transport outcomes are observed through `observeCrashReportOutcome` for
  /// diagnostics, but neither can veto crash recording or the process death
  /// claim.
  ///
  /// The vector must be the architecture collector's public vector for the
  /// admitted thread's ISA. A mismatch or zero faulting-thread koid is invalid
  /// exception evidence before any lane is offered, because otherwise routing
  /// could decline every lane and only then discover that the mandatory fatal
  /// report cannot be written honestly.
  public mutating func deliverExceptionWithCrashReportPublication(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    registers vector: PublicCrashRegisterVector,
    reportOutput: UnsafeMutableRawBufferPointer,
    sendReportBytes: (UnsafeRawBufferPointer) -> Bool,
    observeCrashReportOutcome: (CrashReportTransportOutcome) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionDeliveryOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    guard threadKoid != 0, vector.isa == snapshot.isa else {
      return .invalidExceptionEvidence
    }
    return deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: { reportMessage in
        let outcome = CrashReportTransportPublication.send(
          message: reportMessage,
          registers: vector,
          isa: snapshot.isa,
          threadKoid: threadKoid,
          output: reportOutput,
          transport: sendReportBytes)
        observeCrashReportOutcome(outcome)
      },
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// The diagnostic-projection form of
  /// `deliverExceptionWithCrashReportPublication`. aarch64 and rv64 diagnostic
  /// snapshots contain the public crash vector; x64 evidence is not relabeled
  /// and therefore produces `.diagnosticNotProjectable` if the route becomes
  /// unhandled. Producers with x64's collector vector must use the vector form
  /// so fatal reporting is available on every supported architecture.
  public mutating func deliverExceptionWithProjectedCrashReportPublication(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    reportOutput: UnsafeMutableRawBufferPointer,
    sendReportBytes: (UnsafeRawBufferPointer) -> Bool,
    observeCrashReportOutcome: (CrashReportTransportOutcome) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionDeliveryOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    guard threadKoid != 0 else { return .invalidExceptionEvidence }
    return deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: { reportMessage in
        let outcome = CrashReportTransportPublication.sendProjectingDiagnostic(
          message: reportMessage,
          isa: snapshot.isa,
          threadKoid: threadKoid,
          output: reportOutput,
          transport: sendReportBytes)
        observeCrashReportOutcome(outcome)
      },
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// Terminate for memory-owner-proved backing failure exactly as
  /// `terminateForBackingFailure`, while the process-registered reporter edge
  /// is the canonical `.memoryError` public crash-report publication of the
  /// same typed evidence. `threadKoid` is the object owner's nonzero public
  /// identity of the exact faulting thread; execution snapshots deliberately
  /// do not restate object identity. Transport is bounded and best-effort;
  /// publication and transport outcomes are observable but never veto system
  /// crash recording or the backing-failure death claim.
  public mutating func terminateForBackingFailureWithCrashReportPublication(
    _ evidence: BackingFailureEvidence,
    faulting token: ThreadExecutionToken,
    threadKoid: UInt64,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    reportOutput: UnsafeMutableRawBufferPointer,
    sendReportBytes: (UnsafeRawBufferPointer) -> Bool,
    observeCrashReportOutcome: (CrashReportTransportOutcome) -> Void = { _ in },
    recordCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessBackingFailureTerminationOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    guard threadKoid != 0, evidence.registers.isa == snapshot.isa else {
      return .invalidEvidence
    }
    return terminateForBackingFailure(
      evidence,
      faulting: token,
      resources: resources,
      jobs: &jobs,
      sendCrashReport: { reportEvidence in
        let outcome = CrashReportTransportPublication.sendBackingFailure(
          reportEvidence,
          isa: snapshot.isa,
          threadKoid: threadKoid,
          output: reportOutput,
          transport: sendReportBytes)
        observeCrashReportOutcome(outcome)
      },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }
}
