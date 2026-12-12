import TarwinSyscallExact

/// Exact wire and ownership edges of the debugging surface of LibTessera
/// section 20.2 and Tarwin section 11.4: `Crash.setReporter`,
/// `Debug.isAttached` and `Debug.break`. These validators are independent
/// of the handle table, exception-lane registry and channel transport.
/// They pin the order in which capability evidence is consumed, the
/// replacement ownership of a process crash reporter, the strict boolean
/// result of attachment discovery, and the deliberately non-fatal routing
/// of a manual break. Handle existence, object type and rights, signed-note
/// entitlement evaluation, lane storage and the contents of an exception
/// message remain implementation evidence.

/// What the caller-visible handle resolution step of `Crash.setReporter`
/// proved. The oracle consumes this as evidence rather than reimplementing
/// the handle table; its subject is what the call does with the evidence.
public enum CrashReporterHandleEvidence: Equatable, Sendable {
  case invalidHandle
  case wrongType
  case accessDenied
  /// A live Channel handle carrying Write. Only this evidence reaches the
  /// entitlement and registration edges.
  case writeChannelGranted
}

/// What the exception-reporting composition can prove about the calling
/// process after the entitlement has been accepted.
public enum CrashReporterProcessEvidence: Equatable, Sendable {
  /// The kernel has no exception space, so no report destination can be
  /// registered even for a live process.
  case noExceptionSpace
  /// The process is still live. `freeRecordAvailable` is the fixed-pool
  /// admission edge for a first registration; replacement of an existing
  /// reporter reuses its occupied record and therefore does not need a
  /// free one.
  case live(freeRecordAvailable: Bool, alreadyRegistered: Bool)
  /// A terminating process has no future unhandled-exception report to
  /// send, so registration is BadState.
  case terminating
}

/// The externally visible outcome of `Crash.setReporter`.
public enum CrashReporterWireOutcome: Equatable, Sendable {
  case registered(replaced: Bool)
  case refused(SyscallErrorCode)
}

/// The ordered capability and ownership edges of one call. The list is
/// wire evidence because a direct trap issuer must observe the same
/// refusal without side effects that a later edge would have produced.
public enum CrashReporterWireStep: Equatable, Sendable {
  case resolveChannelHandle
  case askCrashReporterEntitlement
  case inspectExceptionSpace
  case publishRegistration
}

/// The object-reference edge the registration performs. On every refusal
/// the previous registration, if any, remains untouched. On replacement the
/// new reporter is published before the old object reference is released,
/// so no transient unregistered state is observable.
public enum CrashReporterOwnershipEdge: Equatable, Sendable {
  case noMutation
  case installedFirstReporter
  case replacedAfterPublication
}

public struct CrashReporterWirePlan: Equatable, Sendable {
  public var outcome: CrashReporterWireOutcome
  public var steps: [CrashReporterWireStep]
  public var ownership: CrashReporterOwnershipEdge

  public init(
    outcome: CrashReporterWireOutcome, steps: [CrashReporterWireStep],
    ownership: CrashReporterOwnershipEdge
  ) {
    self.outcome = outcome
    self.steps = steps
    self.ownership = ownership
  }
}

/// Evaluate `Crash.setReporter` in production edge order. Handle lookup is
/// always first, including before the entitlement query: a bad handle keeps
/// its ordinary InvalidHandle/WrongType/AccessDenied answer rather than
/// being hidden behind NotEntitled. Entitlement evidence is never consulted
/// for a handle that did not resolve, and exception-space state is never
/// consulted for a caller without the entitlement. A first registration
/// needs one free fixed record, while replacement reuses the occupied one;
/// fixed-pool exhaustion therefore cannot refuse replacement.
public func assessCrashReporterWire(
  handle: CrashReporterHandleEvidence,
  entitled: Bool,
  process: CrashReporterProcessEvidence
) -> CrashReporterWirePlan {
  var steps: [CrashReporterWireStep] = [.resolveChannelHandle]
  switch handle {
  case .invalidHandle:
    return CrashReporterWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, ownership: .noMutation)
  case .wrongType:
    return CrashReporterWirePlan(
      outcome: .refused(.wrongType), steps: steps, ownership: .noMutation)
  case .accessDenied:
    return CrashReporterWirePlan(
      outcome: .refused(.accessDenied), steps: steps, ownership: .noMutation)
  case .writeChannelGranted:
    break
  }

  steps.append(.askCrashReporterEntitlement)
  guard entitled else {
    return CrashReporterWirePlan(
      outcome: .refused(.notEntitled), steps: steps, ownership: .noMutation)
  }

  steps.append(.inspectExceptionSpace)
  switch process {
  case .noExceptionSpace, .terminating:
    return CrashReporterWirePlan(
      outcome: .refused(.badState), steps: steps, ownership: .noMutation)
  case .live(let freeRecordAvailable, let alreadyRegistered):
    guard alreadyRegistered || freeRecordAvailable else {
      return CrashReporterWirePlan(
        outcome: .refused(.outOfMemory), steps: steps, ownership: .noMutation)
    }
    steps.append(.publishRegistration)
    return CrashReporterWirePlan(
      outcome: .registered(replaced: alreadyRegistered), steps: steps,
      ownership: alreadyRegistered ? .replacedAfterPublication : .installedFirstReporter)
  }
}

/// The strict result-word shape of `Debug.isAttached`. The kernel ABI
/// carries a boolean in the first result word; no other integer is a valid
/// spelling of attachment state.
public enum DebugIsAttachedResultWireAssessment: Equatable, Sendable {
  case valid(attached: Bool)
  case nonBoolean(UInt64)
}

public func assessDebugIsAttachedResultWire(
  firstWord: UInt64
) -> DebugIsAttachedResultWireAssessment {
  switch firstWord {
  case 0: return .valid(attached: false)
  case 1: return .valid(attached: true)
  default: return .nonBoolean(firstWord)
  }
}

/// Lane-binding facts at the instant `Debug.isAttached` is answered. Job
/// and system lanes are included in the input precisely so the oracle can
/// prove that they do not count: they receive only exceptions the process
/// did not handle and are not debuggers of the process.
public struct DebugAttachmentEvidence: Equatable, Sendable {
  public var threadLaneBound: Bool
  public var processLaneBound: Bool
  public var jobLaneBound: Bool
  public var systemLaneBound: Bool

  public init(
    threadLaneBound: Bool, processLaneBound: Bool,
    jobLaneBound: Bool, systemLaneBound: Bool
  ) {
    self.threadLaneBound = threadLaneBound
    self.processLaneBound = processLaneBound
    self.jobLaneBound = jobLaneBound
    self.systemLaneBound = systemLaneBound
  }
}

/// `Debug.isAttached` is the volatile union of exactly the thread and
/// process lanes. The answer is not a transaction with a later
/// `Debug.break`; attachment can change after it is read.
public func assessDebugAttachmentWire(_ evidence: DebugAttachmentEvidence) -> Bool {
  evidence.threadLaneBound || evidence.processLaneBound
}

/// How a manual break ends. The important section 11.4 edge is negative as
/// well as positive: a break nobody handles is a no-op, never a fatal
/// unhandled exception, and it never continues into job or system lanes.
public enum DebugBreakWireOutcome: Equatable, Sendable {
  case noDebuggerNoOperation
  case resumed(ExceptionRoutePosition)
  case terminatedByHandler(ExceptionRoutePosition)
  case threadStopped(ExceptionRoutePosition)
  case unhandledNoOperation
}

public struct DebugBreakWireTrace: Equatable, Sendable {
  public var attempted: [ExceptionRoutePosition]
  public var outcome: DebugBreakWireOutcome

  public init(attempted: [ExceptionRoutePosition], outcome: DebugBreakWireOutcome) {
    self.attempted = attempted
    self.outcome = outcome
  }
}

/// Evaluate `Debug.break` over only the lanes a debugger may occupy. The
/// caller supplies current binding evidence because `Debug.isAttached`'s
/// earlier answer is volatile. A bound lane can still be absent by the time
/// the offer is made, represented by `.noHandler` or `.offerFailed`; both
/// pass control to the other own lane. When neither own lane finishes the
/// break, no job lane, system crash handler, crash report or process
/// termination edge exists.
public func evaluateDebugBreakWire(
  evidence: DebugAttachmentEvidence,
  events: [ExceptionLaneEvent]
) -> DebugBreakWireTrace {
  var route: [ExceptionRoutePosition] = []
  if evidence.threadLaneBound { route.append(.thread) }
  if evidence.processLaneBound { route.append(.process) }
  guard !route.isEmpty else {
    return DebugBreakWireTrace(attempted: [], outcome: .noDebuggerNoOperation)
  }

  var attempted: [ExceptionRoutePosition] = []
  for (index, lane) in route.enumerated() {
    let event = index < events.count ? events[index] : .offerFailed
    switch event {
    case .noHandler:
      continue
    case .offerFailed, .answerUnhandled:
      attempted.append(lane)
    case .answerResume:
      attempted.append(lane)
      return DebugBreakWireTrace(attempted: attempted, outcome: .resumed(lane))
    case .answerTerminate:
      attempted.append(lane)
      return DebugBreakWireTrace(attempted: attempted, outcome: .terminatedByHandler(lane))
    case .stopped:
      attempted.append(lane)
      return DebugBreakWireTrace(attempted: attempted, outcome: .threadStopped(lane))
    }
  }
  return DebugBreakWireTrace(attempted: attempted, outcome: .unhandledNoOperation)
}
