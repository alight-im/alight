import TarwinSyscallExact

/// Exact wire and ownership edges of the train-private exception-control
/// bank of Tarwin section 11.4: `Debug.bindException`,
/// `Debug.unbindException` and `Debug.answerException`. The oracle is
/// independent of the resource directory, handle table, lane registry and
/// channel transport. It records the order in which capability evidence is
/// consumed, fixed-pool replacement, the non-answering unbind edge and the
/// exact once-only exchange match. Object identity, lane storage, channel
/// delivery and the contents of exception messages remain implementation
/// evidence.

/// What the Debug-resource proof established. A handle that does not prove
/// the registered Debug resource is NotEntitled whether it lacked Inspect
/// or named another resource object; the distinction remains resource
/// implementation evidence.
public enum ExceptionControlResourceEvidence: Equatable, Sendable {
  case invalidHandle
  case wrongType
  case notProven
  case proven
}

/// What one subject-handle publication established. The object type itself
/// selects the lane; there is no mode word. `wrongType` is a live object
/// outside the thread/process/job lane vocabulary, while `accessDenied` is
/// a subject publication without Inspect.
public enum ExceptionSubjectEvidence: Equatable, Sendable {
  case invalidHandle
  case accessDenied
  case wrongType
  case thread
  case process
  case job
}

/// What one exception-channel publication established for the operation's
/// required direction. Binding needs Write because the kernel writes offers;
/// answering needs Read because the handler consumes those offers.
public enum ExceptionChannelEvidence: Equatable, Sendable {
  case invalidHandle
  case wrongType
  case accessDenied
  case granted
}

public enum ExceptionControlWireOutcome: Equatable, Sendable {
  case bound(replaced: Bool)
  case unbound
  case answered
  case refused(SyscallErrorCode)
}

public enum ExceptionControlWireStep: Equatable, Sendable {
  case validateResponseVocabulary
  case inspectExceptionSpace
  case proveDebugResource
  case resolveSubject
  case resolveWritableChannel
  case publishBinding
  case removeBinding
  case resolveReadableChannel
  case matchOpenExchange
}

/// The ownership edge performed by one control call. Every refusal keeps
/// the old binding and exchange untouched. Replacement publishes the new
/// handler before releasing the old one. Unbind removes the lane without
/// answering any exchange that may still be open on the old handler:
/// exchange ownership remains with the handler object's close/destruction
/// and the faulting thread's own termination edges. Answering settles only
/// the exact pending exchange and never changes a lane binding.
public enum ExceptionControlOwnershipEdge: Equatable, Sendable {
  case noMutation
  case installedFirstBinding
  case replacedAfterPublication
  case removedWithoutAnsweringExchanges
  /// The exact pending exchange was settled once. No lane binding changes.
  case settledOpenExchange
}

public struct ExceptionControlWirePlan: Equatable, Sendable {
  public var outcome: ExceptionControlWireOutcome
  public var steps: [ExceptionControlWireStep]
  public var ownership: ExceptionControlOwnershipEdge

  public init(
    outcome: ExceptionControlWireOutcome, steps: [ExceptionControlWireStep],
    ownership: ExceptionControlOwnershipEdge
  ) {
    self.outcome = outcome
    self.steps = steps
    self.ownership = ownership
  }
}

private func exceptionControlResourcePlan(
  _ resource: ExceptionControlResourceEvidence,
  steps: inout [ExceptionControlWireStep]
) -> ExceptionControlWirePlan? {
  steps.append(.proveDebugResource)
  switch resource {
  case .invalidHandle:
    return ExceptionControlWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, ownership: .noMutation)
  case .wrongType:
    return ExceptionControlWirePlan(
      outcome: .refused(.wrongType), steps: steps, ownership: .noMutation)
  case .notProven:
    return ExceptionControlWirePlan(
      outcome: .refused(.notEntitled), steps: steps, ownership: .noMutation)
  case .proven:
    return nil
  }
}

private func exceptionControlSubjectPlan(
  _ subject: ExceptionSubjectEvidence,
  steps: inout [ExceptionControlWireStep]
) -> ExceptionControlWirePlan? {
  steps.append(.resolveSubject)
  switch subject {
  case .invalidHandle:
    return ExceptionControlWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, ownership: .noMutation)
  case .accessDenied:
    return ExceptionControlWirePlan(
      outcome: .refused(.accessDenied), steps: steps, ownership: .noMutation)
  case .wrongType:
    return ExceptionControlWirePlan(
      outcome: .refused(.wrongType), steps: steps, ownership: .noMutation)
  case .thread, .process, .job:
    return nil
  }
}

/// Evaluate `Debug.bindException` in production edge order. The absence of
/// exception machinery is composition state before user capability evidence;
/// the resource proof then precedes the subject, and the subject precedes
/// the channel. A first binding needs one free fixed lane record, while
/// rebinding an occupied lane needs none. A terminated thread or process
/// subject is BadState after the handles have been proved, and every
/// refusal leaves the existing lane registration unchanged.
public func assessDebugBindExceptionWire(
  exceptionSpaceBound: Bool,
  resource: ExceptionControlResourceEvidence,
  subject: ExceptionSubjectEvidence,
  channel: ExceptionChannelEvidence,
  subjectLive: Bool,
  laneAlreadyBound: Bool,
  freeRecordAvailable: Bool
) -> ExceptionControlWirePlan {
  var steps: [ExceptionControlWireStep] = [.inspectExceptionSpace]
  guard exceptionSpaceBound else {
    return ExceptionControlWirePlan(
      outcome: .refused(.badState), steps: steps, ownership: .noMutation)
  }
  if let plan = exceptionControlResourcePlan(resource, steps: &steps) { return plan }
  if let plan = exceptionControlSubjectPlan(subject, steps: &steps) { return plan }

  steps.append(.resolveWritableChannel)
  switch channel {
  case .invalidHandle:
    return ExceptionControlWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, ownership: .noMutation)
  case .wrongType:
    return ExceptionControlWirePlan(
      outcome: .refused(.wrongType), steps: steps, ownership: .noMutation)
  case .accessDenied:
    return ExceptionControlWirePlan(
      outcome: .refused(.accessDenied), steps: steps, ownership: .noMutation)
  case .granted:
    break
  }

  guard subjectLive else {
    return ExceptionControlWirePlan(
      outcome: .refused(.badState), steps: steps, ownership: .noMutation)
  }
  guard laneAlreadyBound || freeRecordAvailable else {
    return ExceptionControlWirePlan(
      outcome: .refused(.outOfMemory), steps: steps, ownership: .noMutation)
  }
  steps.append(.publishBinding)
  return ExceptionControlWirePlan(
    outcome: .bound(replaced: laneAlreadyBound), steps: steps,
    ownership: laneAlreadyBound ? .replacedAfterPublication : .installedFirstBinding)
}

/// Evaluate `Debug.unbindException`. Unbinding uses the same resource and
/// subject proof order as binding but no channel lookup and no liveness
/// refusal: a lane record that still exists for a terminating subject is
/// removal evidence, not a new binding. Success removes exactly that lane
/// and answers no open exchange as part of the removal edge.
public func assessDebugUnbindExceptionWire(
  exceptionSpaceBound: Bool,
  resource: ExceptionControlResourceEvidence,
  subject: ExceptionSubjectEvidence,
  laneBound: Bool
) -> ExceptionControlWirePlan {
  var steps: [ExceptionControlWireStep] = [.inspectExceptionSpace]
  guard exceptionSpaceBound else {
    return ExceptionControlWirePlan(
      outcome: .refused(.badState), steps: steps, ownership: .noMutation)
  }
  if let plan = exceptionControlResourcePlan(resource, steps: &steps) { return plan }
  if let plan = exceptionControlSubjectPlan(subject, steps: &steps) { return plan }

  guard laneBound else {
    return ExceptionControlWirePlan(
      outcome: .refused(.notFound), steps: steps, ownership: .noMutation)
  }
  steps.append(.removeBinding)
  return ExceptionControlWirePlan(
    outcome: .unbound, steps: steps,
    ownership: .removedWithoutAnsweringExchanges)
}

/// The result of issuing one exception-exchange serial. Every nonzero
/// UInt64 value may be issued exactly once in monotonic order. Issuing
/// `UInt64.max` moves the counter to terminal zero; terminal zero opens no
/// further exchange. This fail-closed edge is what makes the exchange
/// identity words never zero and never reused rather than merely unlikely
/// to repeat in practice.
public enum ExceptionExchangeSerialIssue: Equatable, Sendable {
  case issued(serial: UInt64, next: UInt64)
  case exhausted
}

public func assessExceptionExchangeSerialIssue(
  current: UInt64
) -> ExceptionExchangeSerialIssue {
  guard current != 0 else { return .exhausted }
  return .issued(serial: current, next: current &+ 1)
}

/// What the exchange registry knows about the answer's three exact
/// identity words. All three must match one pending exchange: the
/// never-reused thread koid, the never-reused exchange serial and the koid
/// of the handler channel the offer was written to. Zero values need no
/// separate malformed rule because they cannot match the nonzero identities
/// of an open exchange; they are simply NotFound.
public struct ExceptionExchangeMatchEvidence: Equatable, Sendable {
  public var pending: Bool
  public var threadMatches: Bool
  public var serialMatches: Bool
  public var handlerMatches: Bool

  public init(
    pending: Bool, threadMatches: Bool, serialMatches: Bool, handlerMatches: Bool
  ) {
    self.pending = pending
    self.threadMatches = threadMatches
    self.serialMatches = serialMatches
    self.handlerMatches = handlerMatches
  }

  public var exactPendingMatch: Bool {
    pending && threadMatches && serialMatches && handlerMatches
  }
}

/// Evaluate `Debug.answerException`. The response vocabulary is malformed
/// wire before any composition or object evidence. Thereafter exception
/// machinery state precedes the readable channel lookup, and only an exact
/// pending triple match accepts the answer. A repeated answer, stale
/// serial, wrong thread, wrong channel or already-settled exchange is
/// NotFound and mutates nothing; the first exact answer settles the
/// exchange, so a second identical call can never succeed.
public func assessDebugAnswerExceptionControlWire(
  response: UInt64,
  exceptionSpaceBound: Bool,
  channel: ExceptionChannelEvidence,
  exchange: ExceptionExchangeMatchEvidence
) -> ExceptionControlWirePlan {
  var steps: [ExceptionControlWireStep] = [.validateResponseVocabulary]
  guard case .valid = assessDebugAnswerExceptionWire(response: response) else {
    return ExceptionControlWirePlan(
      outcome: .refused(.invalidArgument), steps: steps, ownership: .noMutation)
  }

  steps.append(.inspectExceptionSpace)
  guard exceptionSpaceBound else {
    return ExceptionControlWirePlan(
      outcome: .refused(.badState), steps: steps, ownership: .noMutation)
  }

  steps.append(.resolveReadableChannel)
  switch channel {
  case .invalidHandle:
    return ExceptionControlWirePlan(
      outcome: .refused(.invalidHandle), steps: steps, ownership: .noMutation)
  case .wrongType:
    return ExceptionControlWirePlan(
      outcome: .refused(.wrongType), steps: steps, ownership: .noMutation)
  case .accessDenied:
    return ExceptionControlWirePlan(
      outcome: .refused(.accessDenied), steps: steps, ownership: .noMutation)
  case .granted:
    break
  }

  steps.append(.matchOpenExchange)
  guard exchange.exactPendingMatch else {
    return ExceptionControlWirePlan(
      outcome: .refused(.notFound), steps: steps, ownership: .noMutation)
  }
  return ExceptionControlWirePlan(
    outcome: .answered, steps: steps, ownership: .settledOpenExchange)
}
