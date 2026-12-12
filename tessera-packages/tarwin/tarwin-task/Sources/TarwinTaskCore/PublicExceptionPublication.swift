/// Lane-typed exception routing and the publication of public
/// `TarwinException/offer` and `TarwinCrash/report` bytes from one captured
/// diagnostic message. The codecs of TA-085 and TA-086 own exact byte shape;
/// this composition owns the evidence boundary in front of them:
///
/// - routing position decides the lane type, never the channel sender, so a
///   job lane's subject is the exact ancestor job koid streamed out of the
///   job table rather than a restated scalar;
/// - every scalar of the wire message is derived from the one
///   `ExceptionMessage` the trap capture produced, so faulting address,
///   backtrace and cause cannot drift between the diagnostic and public
///   evidence of the same fault;
/// - register evidence crosses only as the typed `PublicCrashRegisterVector`,
///   with the diagnostic projection admitted where it is total and rejected
///   with its own outcome everywhere else, so x64 trap-frame order can never
///   be relabeled as the public user-register layout.
///
/// Nothing here allocates, copies variably sized evidence into scratch, or
/// sends on a channel; publication writes into the caller-pinned channel
/// buffer during the routing walk exactly where the borrowed trap storage is
/// still valid.

/// Outcome of publishing one public exception offer. `diagnosticNotProjectable`
/// is distinct from every wire refusal: the diagnostic snapshot is not
/// malformed wire input, it is evidence that cannot become the public vector
/// on this ISA at all (x64 trap-frame order, or a wrong-shape payload), and
/// the composition must fall back to the architecture crash collector rather
/// than write an offer.
public enum ExceptionOfferPublicationOutcome: Equatable, Sendable {
  case written(Int)
  case diagnosticNotProjectable
  case refused(ExceptionOfferWireWriteIssue)
}

/// Outcome of publishing one public crash report, with the same separation
/// between unprojectable diagnostic evidence and malformed wire input.
public enum CrashReportPublicationOutcome: Equatable, Sendable {
  case written(Int)
  case diagnosticNotProjectable
  case refused(CrashReportWireWriteIssue)
}

public enum ExceptionOfferPublication {
  private static func map(_ outcome: ExceptionOfferWireWriteOutcome)
    -> ExceptionOfferPublicationOutcome
  {
    switch outcome {
    case .written(let count): .written(count)
    case .refused(let issue): .refused(issue)
    }
  }

  /// Write the public offer of one routing lane from a collector-proved public
  /// register vector. Every scalar except the exchange, lane and object
  /// identities is taken from `message` itself; the vector must carry the ISA
  /// of the faulting thread. Validation inside the wire codec remains total
  /// before byte one.
  @discardableResult
  public static func write(
    exchange: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferPublicationOutcome {
    map(
      ExceptionOfferWire.write(
        exchange: exchange,
        kind: message.kind,
        isa: isa,
        lane: lane,
        threadKoid: threadKoid,
        processKoid: processKoid,
        faultingAddress: message.faultingAddress,
        registers: vector,
        backtrace: message.backtrace,
        into: output))
  }

  /// Write the public offer of one routing lane by projecting the message's
  /// borrowed diagnostic register snapshot. The projection is total only where
  /// the diagnostic layout contains the whole public layout (aarch64, rv64);
  /// x64 and malformed-width evidence answer `.diagnosticNotProjectable`
  /// without touching the output, so the composition can substitute the
  /// architecture crash collector's vector through `write(exchange:lane:
  /// message:registers:isa:threadKoid:processKoid:into:)` instead.
  @discardableResult
  public static func writeProjectingDiagnostic(
    exchange: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferPublicationOutcome {
    guard let vector = message.copyPublicCrashRegisters(isa: isa) else {
      return .diagnosticNotProjectable
    }
    return write(
      exchange: exchange,
      lane: lane,
      message: message,
      registers: vector,
      isa: isa,
      threadKoid: threadKoid,
      processKoid: processKoid,
      into: output)
  }
}

public enum CrashReportPublication {
  private static func map(_ outcome: CrashReportWireWriteOutcome)
    -> CrashReportPublicationOutcome
  {
    switch outcome {
    case .written(let count): .written(count)
    case .refused(let issue): .refused(issue)
    }
  }

  /// Write the public crash report of one unhandled synchronous fault from a
  /// collector-proved public register vector. The cause is the message's exact
  /// synchronous-fault kind; backing failure has its own terminal composition
  /// and never passes through this exception-cause edge.
  @discardableResult
  public static func write(
    message: ExceptionMessage,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportPublicationOutcome {
    map(
      CrashReportWire.write(
        cause: .exception(message.kind),
        isa: isa,
        threadKoid: threadKoid,
        faultingAddress: message.faultingAddress,
        registers: vector,
        backtrace: message.backtrace,
        into: output))
  }

  /// Write the public crash report of one unhandled synchronous fault by
  /// projecting the message's borrowed diagnostic register snapshot, under
  /// the same projection-totality rule as the exception offer.
  @discardableResult
  public static func writeProjectingDiagnostic(
    message: ExceptionMessage,
    isa: TaskISA,
    threadKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportPublicationOutcome {
    guard let vector = message.copyPublicCrashRegisters(isa: isa) else {
      return .diagnosticNotProjectable
    }
    return write(
      message: message,
      registers: vector,
      isa: isa,
      threadKoid: threadKoid,
      into: output)
  }

  /// Write the public crash report of memory-owner-proved backing failure.
  /// The memory owner supplies no synchronous-fault kind or runtime
  /// diagnostic; this composition fixes the cause to `.memoryError` while
  /// preserving the exact faulting address, public-width register vector and
  /// backtrace captured at the backing-failure boundary. Validation remains
  /// total before byte one.
  @discardableResult
  public static func writeBackingFailure(
    _ evidence: BackingFailureEvidence,
    isa: TaskISA,
    threadKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportPublicationOutcome {
    map(
      CrashReportWire.write(
        backingFailure: evidence,
        isa: isa,
        threadKoid: threadKoid,
        into: output))
  }
}

extension ExceptionRouter {
  private static func attemptLane(
    _ channel: UInt64?,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution? {
    guard let channel, channel != 0 else { return nil }
    switch deliver(channel, lane, message) {
    case .unavailable: return nil
    case .resumeThread: return .threadResumed(channel: channel)
    case .terminateThread: return .threadTerminated(channel: channel)
    case .waitStopped: return .threadStopped(channel: channel)
    }
  }

  /// Route one synchronous fault in exact lane order while telling the
  /// delivery closure which public lane each attempt is. The order is the
  /// thread lane, the process lane, every ancestor job lane nearest-first
  /// streamed from the job table with its exact subject koid, then the system
  /// crash handler; a zero channel is absent exactly as in `route`. The lane
  /// facts make the delivered evidence sufficient to write a canonical public
  /// `TarwinException/offer`: a thread or process lane subject is proved
  /// against the faulting object identities the caller supplies, a job lane
  /// names the exact ancestor whose channel was offered, and the system crash
  /// handler carries no subject.
  ///
  /// `threadKoid` and `processKoid` are the nonzero faulting-object identities
  /// of the admitted thread and its process. Delivery must not reenter the
  /// router and must copy any message bytes it retains.
  public static func routeLanes(
    _ message: ExceptionMessage,
    threadChannel: UInt64?,
    threadKoid: UInt64,
    processChannel: UInt64?,
    processKoid: UInt64,
    jobTable: borrowing JobTable,
    owningJob: UInt64,
    systemCrashHandler: UInt64?,
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult
  ) -> ExceptionResolution {
    if let result = attemptLane(
      threadChannel, lane: .thread(threadKoid: threadKoid),
      message: message, deliver: deliver)
    { return result }
    if let result = attemptLane(
      processChannel, lane: .process(processKoid: processKoid),
      message: message, deliver: deliver)
    { return result }
    var handled: ExceptionResolution?
    _ = jobTable.forEachExceptionLane(of: owningJob) { jobKoid, channel in
      guard handled == nil else { return false }
      if let result = attemptLane(
        channel, lane: .job(jobKoid: jobKoid),
        message: message, deliver: deliver)
      {
        handled = result
        return false
      }
      return true
    }
    if let handled { return handled }
    if let result = attemptLane(
      systemCrashHandler, lane: .systemCrashHandler,
      message: message, deliver: deliver)
    { return result }
    return .processTerminated(recordCrashReport: true)
  }
}
