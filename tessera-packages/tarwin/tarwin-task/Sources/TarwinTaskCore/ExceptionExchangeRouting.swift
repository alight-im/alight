/// The result the channel/sleep owner reports for one published exception
/// offer. This outcome deliberately names transport progress rather than the
/// exception decision: the decision itself lives only in
/// `ExceptionExchangeTable`, where handler answers, handler closure and wait
/// interruption are exact once-only mutations.
public enum ExceptionExchangeSendOutcome: Equatable, Sendable {
  /// The channel did not accept the complete offer and the faulting thread
  /// never began waiting for this lane. The routing composition closes the
  /// still-pending exchange and continues at the next lane exactly as it does
  /// for an absent or unavailable handler.
  case transportRefused
  /// The wait ended because the exact public answer triple arrived. The
  /// routing composition replays that evidence through `ExceptionExchangeTable.answer`;
  /// a stale or already-settled exchange therefore cannot be decided twice.
  case answered(ExceptionExchangeResponse)
  /// The wait ended because the handler channel can answer nothing more. The
  /// routing composition uses the table's handler-chain settlement, which also
  /// releases every other pending wait on exactly that handler.
  case handlerClosed
  /// The wait ended because an independent thread/process/job stop reached
  /// the faulting thread. This is interruption evidence, never a handler's
  /// terminate-thread answer.
  case waitStopped
}

/// Synchronous exchange-backed routing of canonical public exception offers.
///
/// This namespace joins four edges that are incorrect when composed loosely:
///
/// - `ExceptionExchangeTable` opens the exact `(thread, serial, handler)`
///   ownership record before any byte is offered;
/// - `ExceptionExchangeOfferPublication` serializes the table-issued serial
///   into the public `TarwinException/offer` bytes, or closes the pending
///   record when publication cannot complete;
/// - the IPC/scheduler owner copies those bytes to the lane channel and waits
///   until exchange ownership records an answer, handler closure or stop;
/// - the same routing walk closes the exact generationed token and translates
///   only the table's consumed end state into `ExceptionHandlerResult`.
///
/// The lane `channel` values used with this composition are the nonzero object
/// identities of the handler channel objects, not userspace handle numbers or
/// transport endpoint serials. That is the same handler identity a
/// `Debug.answerException` caller later proves. The bytes passed to
/// `sendAndWait` borrow `output` only for the duration of that call; the
/// transport must copy or enqueue them before returning. `sendAndWait` must
/// not reenter routing. Its result is the serialized wake reason observed by
/// the IPC/scheduler owner; this edge then applies that exact reason through
/// the table owner before closing the generation, so a late answer cannot be
/// manufactured by transport code and a race already serialized in the table
/// keeps its first outcome.
///
/// Nothing here allocates or scans unrelated exchanges. Publication failure,
/// fixed-table exhaustion and serial exhaustion are lane-unavailable evidence:
/// they cannot manufacture a crash report or thread termination, so routing
/// continues under the ordinary unavailable-lane rule.
public enum ExceptionExchangeRoutePublication {
  private static func result(
    afterSend outcome: ExceptionExchangeSendOutcome,
    closing closeOutcome: ExceptionExchangeCloseOutcome
  ) -> ExceptionHandlerResult {
    switch outcome {
    case .transportRefused:
      // Even if a malformed transport mutated the table after reporting that
      // the offer never reached the wait, that answer cannot be authoritative
      // for bytes the handler did not accept. Closing still consumed the exact
      // record; escalation remains the only honest routing meaning.
      return .unavailable
    case .answered(_), .handlerClosed, .waitStopped:
      guard case .closed(let end) = closeOutcome else { return .unavailable }
      switch end {
      case .unhandled, .pending:
        // Pending after a finished wait is a transport-contract violation,
        // never handler evidence. It is grouped with unhandled rather than
        // allowed to resume or terminate the thread.
        return .unavailable
      case .resumeThread:
        return .resumeThread
      case .terminateThread:
        return .terminateThread
      case .stopping:
        return .waitStopped
      }
    }
  }

  private static func finishPublishedOffer(
    table: inout ExceptionExchangeTable,
    token: ExceptionExchangeToken,
    serial: UInt64,
    byteCount: Int,
    channel: UInt64,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ExceptionHandlerResult {
    let offerBytes = UnsafeRawBufferPointer(rebasing: output[0..<byteCount])
    let sent = sendAndWait(channel, lane, serial, token, offerBytes)
    switch sent {
    case .transportRefused:
      break
    case .answered(let response):
      _ = table.answer(
        thread: threadKoid, exchange: serial, handler: channel, response: response)
    case .handlerClosed:
      _ = table.handlerClosed(channel)
    case .waitStopped:
      _ = table.interrupt(token)
    }
    let closed = table.close(token)
    return result(afterSend: sent, closing: closed)
  }

  /// Deliver one lane offer using an already collector-proved public register
  /// vector. The returned value is exactly the delivery result consumed by
  /// `ExceptionRouter.routeLanes` and `ProcessExecutionLifecycle`.
  ///
  /// The closure arguments are `(channel, lane, exchange, token, bytes)`. A
  /// `.transportRefused` result means the complete bytes were not accepted and
  /// no wait began. The three wait-ending results name exact table evidence;
  /// this edge applies that evidence through the table and reads only the
  /// consumed end state, so duplicated or stale transport reports cannot
  /// decide the exchange twice.
  @unsafe public static func deliver(
    table: inout ExceptionExchangeTable,
    channel: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ExceptionHandlerResult {
    switch ExceptionExchangeOfferPublication.openAndWrite(
      table: &table,
      thread: threadKoid,
      handler: channel,
      lane: lane,
      message: message,
      registers: vector,
      isa: isa,
      threadKoid: threadKoid,
      processKoid: processKoid,
      into: output)
    {
    case .published(let token, let serial, let byteCount):
      return finishPublishedOffer(
        table: &table,
        token: token,
        serial: serial,
        byteCount: byteCount,
        channel: channel,
        lane: lane,
        threadKoid: threadKoid,
        output: output,
        sendAndWait: sendAndWait)
    case .invalidIdentity, .duplicateThread, .capacityExhausted, .serialExhausted,
      .diagnosticNotProjectable, .wireRefused:
      return .unavailable
    }
  }

  /// Deliver one lane offer by projecting the diagnostic register payload of
  /// `message` into the public vector where TA-086 defines that projection as
  /// total. x64 and malformed diagnostic shape are unavailable lane evidence;
  /// producers with x64's collector vector use `deliver(table:channel:lane:
  /// message:registers:isa:threadKoid:processKoid:output:sendAndWait:)`.
  @unsafe public static func deliverProjectingDiagnostic(
    table: inout ExceptionExchangeTable,
    channel: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ExceptionHandlerResult {
    switch ExceptionExchangeOfferPublication.openAndWriteProjectingDiagnostic(
      table: &table,
      thread: threadKoid,
      handler: channel,
      lane: lane,
      message: message,
      isa: isa,
      threadKoid: threadKoid,
      processKoid: processKoid,
      into: output)
    {
    case .published(let token, let serial, let byteCount):
      return finishPublishedOffer(
        table: &table,
        token: token,
        serial: serial,
        byteCount: byteCount,
        channel: channel,
        lane: lane,
        threadKoid: threadKoid,
        output: output,
        sendAndWait: sendAndWait)
    case .invalidIdentity, .duplicateThread, .capacityExhausted, .serialExhausted,
      .diagnosticNotProjectable, .wireRefused:
      return .unavailable
    }
  }

  /// Route one captured synchronous fault in exact thread/process/job/system
  /// lane order with exchange-backed public offers. This is the synchronous
  /// routing half only: process termination after every lane declines remains
  /// represented as `ExceptionResolution.processTerminated(recordCrashReport:)`
  /// for the execution owner, exactly as in `ExceptionRouter`.
  @unsafe public static func route(
    table: inout ExceptionExchangeTable,
    message: ExceptionMessage,
    threadChannel: UInt64?,
    processChannel: UInt64?,
    jobTable: borrowing JobTable,
    owningJob: UInt64,
    systemCrashHandler: UInt64?,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ExceptionResolution {
    ExceptionRouter.routeLanes(
      message,
      threadChannel: threadChannel,
      threadKoid: threadKoid,
      processChannel: processChannel,
      processKoid: processKoid,
      jobTable: jobTable,
      owningJob: owningJob,
      systemCrashHandler: systemCrashHandler,
      deliver: { channel, lane, laneMessage in
        unsafe deliver(
          table: &table,
          channel: channel,
          lane: lane,
          message: laneMessage,
          registers: vector,
          isa: isa,
          threadKoid: threadKoid,
          processKoid: processKoid,
          output: output,
          sendAndWait: sendAndWait)
      })
  }

  /// Route one captured synchronous fault with exchange-backed offers whose
  /// public vector is projected from the diagnostic payload where total.
  @unsafe public static func routeProjectingDiagnostic(
    table: inout ExceptionExchangeTable,
    message: ExceptionMessage,
    threadChannel: UInt64?,
    processChannel: UInt64?,
    jobTable: borrowing JobTable,
    owningJob: UInt64,
    systemCrashHandler: UInt64?,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    output: UnsafeMutableRawBufferPointer,
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ExceptionResolution {
    ExceptionRouter.routeLanes(
      message,
      threadChannel: threadChannel,
      threadKoid: threadKoid,
      processChannel: processChannel,
      processKoid: processKoid,
      jobTable: jobTable,
      owningJob: owningJob,
      systemCrashHandler: systemCrashHandler,
      deliver: { channel, lane, laneMessage in
        unsafe deliverProjectingDiagnostic(
          table: &table,
          channel: channel,
          lane: lane,
          message: laneMessage,
          isa: isa,
          threadKoid: threadKoid,
          processKoid: processKoid,
          output: output,
          sendAndWait: sendAndWait)
      })
  }
}

extension ProcessExecutionLifecycle {
  /// Route one captured synchronous fault through this process's exact lanes
  /// while every offer is backed by the supplied fixed exchange table and the
  /// canonical public offer bytes. All validation, termination and crash
  /// ownership remain those of `deliverExceptionLanes`; this entry merely
  /// supplies its delivery closure. The register vector must be the
  /// architecture collector's public vector for the exact admitted thread's
  /// ISA; mismatched vector evidence is invalid exception evidence before any
  /// lane can be skipped merely because publication refused it.
  @unsafe public mutating func deliverExceptionWithExchangePublication(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    exchangeTable: inout ExceptionExchangeTable,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    registers vector: PublicCrashRegisterVector,
    offerOutput output: UnsafeMutableRawBufferPointer,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ProcessExceptionDeliveryOutcome {
    // Repeat only the ownership predicates needed to interpret vector evidence.
    // The synchronized lifecycle cannot mutate the admitted generation between
    // this check and the routing walk below, while preserving the public
    // outcome domain for dead processes, stale tokens and nonrunning threads.
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    guard vector.isa == snapshot.isa else { return .invalidExceptionEvidence }
    return deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: { channel, lane, laneMessage in
        unsafe ExceptionExchangeRoutePublication.deliver(
          table: &exchangeTable,
          channel: channel,
          lane: lane,
          message: laneMessage,
          registers: vector,
          isa: snapshot.isa,
          threadKoid: threadKoid,
          processKoid: processKoid,
          output: output,
          sendAndWait: sendAndWait)
      },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// The diagnostic-projection form of
  /// `deliverExceptionWithExchangePublication`. x64 callers must use the
  /// collector-vector form because equal-width trap-frame words are not the
  /// public debugger register order. The ISA is the exact admitted thread
  /// contract, never a caller-supplied host or machine guess.
  @unsafe public mutating func deliverExceptionWithProjectedExchangePublication(
    _ message: ExceptionMessage,
    faulting token: ThreadExecutionToken,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    exchangeTable: inout ExceptionExchangeTable,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    offerOutput output: UnsafeMutableRawBufferPointer,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false },
    sendAndWait: (
      UInt64, ExceptionOfferLane, UInt64, ExceptionExchangeToken,
      UnsafeRawBufferPointer
    ) -> ExceptionExchangeSendOutcome
  ) -> ProcessExceptionDeliveryOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    return deliverExceptionLanes(
      message,
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: { channel, lane, laneMessage in
        unsafe ExceptionExchangeRoutePublication.deliverProjectingDiagnostic(
          table: &exchangeTable,
          channel: channel,
          lane: lane,
          message: laneMessage,
          isa: snapshot.isa,
          threadKoid: threadKoid,
          processKoid: processKoid,
          output: output,
          sendAndWait: sendAndWait)
      },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }
}
