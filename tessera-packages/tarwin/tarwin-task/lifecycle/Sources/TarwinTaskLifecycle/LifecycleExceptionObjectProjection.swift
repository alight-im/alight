import TarwinCallKernel
import TarwinObject
import TarwinTaskCore

/// Validation failure when task-lifecycle exception evidence is projected
/// into the object/call layer's exception representation. The projection is
/// deliberately evidence conversion only: it never repairs a missing object
/// identity, substitutes a lane subject or treats an empty register image as
/// a routable fault.
public enum LifecycleExceptionObjectProjectionIssue: Equatable, Sendable {
  case zeroThreadKoid
  case zeroProcessKoid
  case threadIdentityMismatch(expected: UInt64, actual: UInt64)
  case processIdentityMismatch(expected: UInt64, actual: UInt64)
  case invalidLane
  case emptyRegisters
  case malformedTIRTrap
}

/// Result of offering one projected exception through the object/call
/// layer's exception machine. `transportRefused` is exactly the machine's
/// false answer: the channel could not take the event and exception routing
/// must continue at the next lane.
public enum LifecycleExceptionObjectTransportOutcome: Equatable, Sendable {
  case offered
  case transportRefused
  case refused(LifecycleExceptionObjectProjectionIssue)
}

/// Result of forwarding one unhandled exception to crash-record or reporter
/// machinery. Recording has no transport result of its own, while a reporter
/// channel can refuse the bounded event.
public enum LifecycleExceptionObjectReportOutcome: Equatable, Sendable {
  case written
  case transportRefused
  case refused(LifecycleExceptionObjectProjectionIssue)
}

/// Result of serializing one projected exception as the object/call layer's
/// canonical exception-offer channel event. Malformed task evidence and a
/// malformed lane are projection refusal; a zero transaction, an impossible
/// wire size and insufficient caller output remain exact transport-shape
/// refusal rather than being relabeled as evidence failure.
public enum LifecycleExceptionObjectOfferWireOutcome: Equatable, Sendable {
  case written(Int)
  case zeroExchange
  case messageTooLarge
  case outputTooSmall(required: Int, actual: Int)
  case encodingRefused
  case refused(LifecycleExceptionObjectProjectionIssue)
}

/// Result of entering the object/call layer's full exception router with
/// projected lifecycle evidence.
public enum LifecycleExceptionObjectRaiseOutcome: Equatable, Sendable {
  case raised(ExceptionDeliveryOutcome)
  case refused(LifecycleExceptionObjectProjectionIssue)
}

/// Exact projection between the task lifecycle's architecture-neutral
/// section-11.4 evidence and the object/call layer's production exception
/// representation. The two packages use different type names because their
/// ownership boundaries differ: task lifecycle evidence is the trap capture
/// and routing input, while object evidence carries the object identities a
/// kernel exception exchange and channel event must name. This projection is
/// the only conversion between them, so cause numbering, runtime-code meaning,
/// lane subjects and borrowed register/backtrace storage cannot drift at a
/// composition boundary.
@safe
public enum LifecycleExceptionObjectProjection {
  /// Convert the exact synchronous-fault domain. Both spellings are total:
  /// memory-owner terminal page-not-mapped evidence is the object layer's
  /// `.pageNotMapped`, and every TIR/runtime-code-bearing kind keeps the same
  /// kind rather than being reduced to generic control-flow evidence.
  @_semantics("tarwin.context.any")
  public static func cause(_ kind: SynchronousFaultKind) -> ExceptionCause {
    switch kind {
    case .unmappedPage: .pageNotMapped
    case .permission: .permission
    case .alignment: .alignment
    case .undefinedInstruction: .undefinedInstruction
    case .breakpoint: .breakpoint
    case .tirTrap(let code): .tirTrap(code: code)
    case .pointerAuthentication: .pointerAuthentication
    case .controlFlow: .controlFlow
    case .forwardEdgeIntegrity: .forwardEdgeIntegrity
    case .returnAddressIntegrity: .returnAddressIntegrity
    case .stackProtector: .stackProtector
    case .stackOverflowGuard: .stackOverflowGuard
    case .tagCheck: .tagCheck
    case .shadowStack: .shadowStack
    }
  }

  /// Convert a canonical task-lifecycle routing lane to the object layer's
  /// destination spelling. This conversion does not prove ancestry or object
  /// ownership; `canonicalLane` is the validation edge for the lane facts.
  @_semantics("tarwin.context.any")
  public static func destination(_ lane: ExceptionOfferLane) -> ExceptionDestination {
    switch lane {
    case .thread(let koid): .thread(threadKoid: koid)
    case .process(let koid): .process(processKoid: koid)
    case .job(let koid): .job(jobKoid: koid)
    case .systemCrashHandler: .systemCrashHandler
    }
  }

  /// Convert an object-router destination back to the task lifecycle's lane
  /// spelling after validating the exact thread/process subject facts. A job
  /// lane requires a nonzero job koid; ancestry remains the router's evidence
  /// and is not restated here.
  @_semantics("tarwin.context.any")
  public static func lane(
    _ destination: ExceptionDestination,
    threadKoid: UInt64,
    processKoid: UInt64
  ) -> ExceptionOfferLane? {
    switch destination {
    case .thread(let koid):
      guard koid != 0, koid == threadKoid else { return nil }
      return .thread(threadKoid: koid)
    case .process(let koid):
      guard koid != 0, koid == processKoid else { return nil }
      return .process(processKoid: koid)
    case .job(let koid):
      guard koid != 0 else { return nil }
      return .job(jobKoid: koid)
    case .systemCrashHandler:
      return .systemCrashHandler
    }
  }

  /// Whether a lane may carry an offer for the exact faulting thread and
  /// process identities. This duplicates none of the router's ordering: it
  /// proves only subject coherence before an exchange can publish it.
  @_semantics("tarwin.context.any")
  public static func canonicalLane(
    _ lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64
  ) -> Bool {
    switch lane {
    case .thread(let koid): koid != 0 && koid == threadKoid
    case .process(let koid): koid != 0 && koid == processKoid
    case .job(let koid): koid != 0
    case .systemCrashHandler: true
    }
  }

  /// Validate the scalar and borrowed-vector facts needed by the object
  /// exception message. Nil is valid evidence. Validation is total before a
  /// message is formed, so malformed evidence can never be partially forwarded
  /// to an exception machine or crash owner.
  // Invariant: the register buffer is only counted here; no word is read and
  // no output storage exists to mutate.
  @_semantics("tarwin.context.any")
  public static func refusal(
    in message: TarwinTaskCore.ExceptionMessage,
    threadKoid: UInt64,
    processKoid: UInt64,
    lane: ExceptionOfferLane? = nil
  ) -> LifecycleExceptionObjectProjectionIssue? {
    guard threadKoid != 0 else { return .zeroThreadKoid }
    guard processKoid != 0 else { return .zeroProcessKoid }
    guard !(unsafe message.registers).isEmpty else { return .emptyRegisters }
    if case .tirTrap(let code) = message.kind, code == 0 { return .malformedTIRTrap }
    if let lane, !canonicalLane(lane, threadKoid: threadKoid, processKoid: processKoid) {
      return .invalidLane
    }
    return nil
  }

  /// Form the object/call layer exception message borrowing exactly the same
  /// pinned register and backtrace words as the lifecycle message. The object
  /// constructor repeats the nonzero/nonempty shape proof; nil means malformed
  /// evidence and no machine or channel edge was entered.
  // Invariant: the input message's pinned storage remains alive for the whole
  // use of the returned object message, exactly as the object layer requires.
  @_semantics("tarwin.context.any")
  @unsafe public static func message(
    _ message: TarwinTaskCore.ExceptionMessage,
    threadKoid: UInt64,
    processKoid: UInt64
  ) -> TarwinObject.ExceptionMessage? {
    guard refusal(in: message, threadKoid: threadKoid, processKoid: processKoid) == nil
    else { return nil }
    return unsafe TarwinObject.ExceptionMessage(
      cause: cause(message.kind),
      threadKoid: threadKoid,
      processKoid: processKoid,
      faultingAddress: message.faultingAddress,
      registers: message.registers,
      backtrace: message.backtrace)
  }

  /// Offer one lifecycle exception through an object/call-layer exception
  /// machine. The exchange, lane and object identities are validated before
  /// the machine is invoked; a zero exchange is transport refusal because the
  /// object wire contract cannot carry it, while malformed task evidence is a
  /// projection refusal. False machine transport remains distinct so routing
  /// can continue at the next lane.
  // Invariant: `handler` is kept alive by the caller's object reference for
  // the machine call, and both vector buffers remain pinned for the same call.
  @_semantics("tarwin.context.any")
  @unsafe public static func offer<Machine: ExceptionMachine>(
    machine: Machine,
    message: TarwinTaskCore.ExceptionMessage,
    exchange: UInt64,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    to handler: UnsafePointer<ObjectHeader>
  ) -> LifecycleExceptionObjectTransportOutcome {
    if let issue = refusal(
      in: message, threadKoid: threadKoid, processKoid: processKoid, lane: lane)
    {
      return .refused(issue)
    }
    guard exchange != 0,
      let projected = unsafe Self.message(
        message, threadKoid: threadKoid, processKoid: processKoid)
    else { return .transportRefused }
    return unsafe machine.offerException(
      projected,
      exchange: exchange,
      lane: destination(lane),
      to: handler)
      ? .offered
      : .transportRefused
  }

  /// Serialize one lifecycle exception as the production object exception
  /// offer. This uses the object/call layer's own canonical encoder after the
  /// evidence conversion, rather than re-implementing its byte layout here.
  /// Validation is total before byte one: malformed evidence, lane incoherence,
  /// a zero exchange, impossible wire size and insufficient output all refuse
  /// without touching `output`. The returned count is the exact event extent.
  // Invariant: `output` is valid writable storage supplied by the caller. No
  // byte of it is written before every refusal domain above has been excluded.
  @_semantics("tarwin.context.any")
  @unsafe public static func writeOffer(
    _ message: TarwinTaskCore.ExceptionMessage,
    exchange: UInt64,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> LifecycleExceptionObjectOfferWireOutcome {
    if let issue = refusal(
      in: message, threadKoid: threadKoid, processKoid: processKoid, lane: lane)
    {
      return .refused(issue)
    }
    guard exchange != 0 else { return .zeroExchange }
    guard let projected = unsafe Self.message(
      message, threadKoid: threadKoid, processKoid: processKoid)
    else { return .refused(.emptyRegisters) }
    guard let required = exceptionWireByteCount(
      registers: (unsafe projected.registers).count,
      backtrace: (unsafe projected.backtrace).count)
    else { return .messageTooLarge }
    guard output.count >= required else {
      return .outputTooSmall(required: required, actual: output.count)
    }
    guard let written = unsafe encodeExceptionMessage(
      projected,
      exchange: exchange,
      lane: destination(lane),
      into: output)
    else { return .encodingRefused }
    return .written(written)
  }

  /// Forward one unhandled lifecycle exception to the process-registered
  /// crash reporter through the object machine. Projection refusal happens
  /// before channel work; a full or closed reporter channel is the exact
  /// `.transportRefused` outcome the router treats as report failure without
  /// delaying process death.
  // Invariant: `reporter` is held by the caller for the machine call, as the
  // object exception machine contract requires.
  @_semantics("tarwin.context.any")
  @unsafe public static func sendCrashReport<Machine: ExceptionMachine>(
    machine: Machine,
    message: TarwinTaskCore.ExceptionMessage,
    threadKoid: UInt64,
    processKoid: UInt64,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> LifecycleExceptionObjectReportOutcome {
    if let issue = refusal(in: message, threadKoid: threadKoid, processKoid: processKoid) {
      return .refused(issue)
    }
    guard let projected = unsafe Self.message(
      message, threadKoid: threadKoid, processKoid: processKoid)
    else { return .transportRefused }
    return unsafe machine.sendCrashReport(projected, to: reporter) ? .written : .transportRefused
  }

  /// Forward one unhandled lifecycle exception to the object machine's crash
  /// recorder with the exact pinned process state supplied by that machine's
  /// owner. Recording is unconditional once projection succeeds; malformed
  /// lifecycle evidence is refused before the recorder can relabel it.
  // Invariant: `process` is the live crashing process state pinned by the
  // caller for the machine call.
  @_semantics("tarwin.context.any")
  @unsafe public static func recordCrash<Machine: ExceptionMachine>(
    machine: Machine,
    message: TarwinTaskCore.ExceptionMessage,
    threadKoid: UInt64,
    processKoid: UInt64,
    process: UnsafeMutablePointer<ProcessCallState>
  ) -> LifecycleExceptionObjectProjectionIssue? {
    if let issue = refusal(in: message, threadKoid: threadKoid, processKoid: processKoid) {
      return issue
    }
    guard let projected = unsafe Self.message(
      message, threadKoid: threadKoid, processKoid: processKoid)
    else { return .emptyRegisters }
    unsafe machine.recordCrash(projected, of: process)
    return nil
  }
}

extension KernelTaskContext where M: ExceptionMachine {
  /// Raise one task-lifecycle exception in this exact calling context through
  /// the object/call layer's production exception router. The object identity
  /// inputs must be the context's own never-reused thread and process koids;
  /// nonzero but foreign identities are invalid evidence rather than an offer
  /// on the wrong subject. The object router's lane order, exchange wait and
  /// unhandled-process termination semantics are then used unchanged.
  // Invariant: `tasks` and `process` remain the pinned storage promised to
  // the context initializer, and the message's vectors stay pinned through
  // the routing walk it enters.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func raiseLifecycleException(
    _ message: TarwinTaskCore.ExceptionMessage,
    threadKoid: UInt64,
    processKoid: UInt64
  ) -> LifecycleExceptionObjectRaiseOutcome {
    if let issue = LifecycleExceptionObjectProjection.refusal(
      in: message, threadKoid: threadKoid, processKoid: processKoid)
    {
      return .refused(issue)
    }
    guard threadKoid == thread else {
      return .refused(.threadIdentityMismatch(expected: thread, actual: threadKoid))
    }
    let contextProcess = unsafe process.pointee.koid
    guard processKoid == contextProcess else {
      return .refused(.processIdentityMismatch(expected: contextProcess, actual: processKoid))
    }
    guard let projected = unsafe LifecycleExceptionObjectProjection.message(
      message, threadKoid: threadKoid, processKoid: processKoid)
    else { return .refused(.emptyRegisters) }
    return .raised(raise(projected))
  }
}
