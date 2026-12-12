import TarwinSyscallExact

/// Independent mutable-evidence oracle for synchronous `Object.wait` after
/// the fixed nonzero UInt32 mask has been validated. EX-123, EX-252, EX-255
/// and EX-266 decide the production transaction; this file restates it over
/// explicit evidence so the handle pin, object-kind mask admission, two
/// level-triggered queue samples, publication-time revalidation and terminal
/// pin release cannot silently drift.

/// Object.wait resolves any object kind with Wait authority. WrongType is not
/// part of this lattice because the lookup deliberately uses kind zero; kind-
/// specific mask admission happens after the object is known.
public enum ObjectWaitHandleEvidence: Equatable, Sendable {
  case missing
  case lackingRights
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .lackingRights: .accessDenied
    case .present: nil
    }
  }
}

/// Whether the exact per-thread `(process, handle)` pin reservation survives
/// the publication-time writer-edge revalidation after a ticket is armed.
public enum ObjectWaitPinRevalidationEvidence: Equatable, Sendable {
  case exactGenerationStillNamesObjectWithWait
  case pinCancelled
  case generationNoLongerExact
}

/// Evidence for one begin edge. Signal words are independent samples because
/// publication may occur between them; the queue's second sample exists
/// precisely to close that race.
public struct ObjectWaitBeginEvidence: Equatable, Sendable {
  public var pinReserved: Bool
  public var handle: ObjectWaitHandleEvidence
  public var pinAttached: Bool
  public var maskAdmittedForObjectKind: Bool
  public var preQueueSignals: UInt32
  public var firstQueueSignals: UInt32
  /// False when the sampled monotonic clock has reached the deadline. The
  /// infinite deadline is always open and therefore simply supplies true.
  public var deadlineOpen: Bool
  /// Both the sleeper slot's unpublished state and serial supply. Either
  /// failure is BadState and indistinguishable on the wire.
  public var sleeperAndSerialAvailable: Bool
  public var republishedSignals: UInt32
  public var ticketSerial: UInt64
  public var revalidation: ObjectWaitPinRevalidationEvidence

  public init(
    pinReserved: Bool,
    handle: ObjectWaitHandleEvidence,
    pinAttached: Bool,
    maskAdmittedForObjectKind: Bool,
    preQueueSignals: UInt32,
    firstQueueSignals: UInt32,
    deadlineOpen: Bool,
    sleeperAndSerialAvailable: Bool,
    republishedSignals: UInt32,
    ticketSerial: UInt64,
    revalidation: ObjectWaitPinRevalidationEvidence
  ) {
    self.pinReserved = pinReserved
    self.handle = handle
    self.pinAttached = pinAttached
    self.maskAdmittedForObjectKind = maskAdmittedForObjectKind
    self.preQueueSignals = preQueueSignals
    self.firstQueueSignals = firstQueueSignals
    self.deadlineOpen = deadlineOpen
    self.sleeperAndSerialAvailable = sleeperAndSerialAvailable
    self.republishedSignals = republishedSignals
    self.ticketSerial = ticketSerial
    self.revalidation = revalidation
  }
}

public enum ObjectWaitBeginOutcome: Equatable, Sendable {
  case ready(signals: UInt32)
  case blocked(ticketSerial: UInt64, cancellationPublishedBeforePark: Bool)
  case refused(SyscallErrorCode)
}

public enum ObjectWaitBeginStep: Equatable, Sendable {
  case validateNonzeroMask
  case reserveExactHandlePin
  case resolveObjectWithWait
  case attachObjectReferenceToPin
  case validateMaskAgainstObjectKind
  case sampleObjectSignalsBeforeQueue
  case releaseUnblockedPin
  case sampleObjectSignalsInQueue
  case inspectDeadline
  case inspectSleeperAndSerial
  case appendWaiter
  case republishObjectSignalsInQueue
  case retractUnpublishedWaiter
  case publishSchedulerBlock
  case revalidateExactHandlePin
  case publishWaitCancellation
}

public struct ObjectWaitBeginPlan: Equatable, Sendable {
  public var outcome: ObjectWaitBeginOutcome
  public var steps: [ObjectWaitBeginStep]

  public init(outcome: ObjectWaitBeginOutcome, steps: [ObjectWaitBeginStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the begin edge of one valid nonzero mask. The pin is reserved
/// before handle resolution so a close or replacement cannot pass unseen.
/// Every completed begin releases it; a blocked begin retains it until the
/// terminal completion edge. Publication-time revalidation can already have
/// finished the ticket cancelled, but begin still returns that ticket: the
/// split/parked completion path owns terminal consumption.
public func assessObjectWaitBeginWire(
  mask: UInt32, evidence: ObjectWaitBeginEvidence
) -> ObjectWaitBeginPlan {
  var steps: [ObjectWaitBeginStep] = [.validateNonzeroMask]
  func refuse(_ error: SyscallErrorCode) -> ObjectWaitBeginPlan {
    ObjectWaitBeginPlan(outcome: .refused(error), steps: steps)
  }
  func releaseAndRefuse(_ error: SyscallErrorCode) -> ObjectWaitBeginPlan {
    steps.append(.releaseUnblockedPin)
    return refuse(error)
  }
  func releaseAndReady(_ signals: UInt32) -> ObjectWaitBeginPlan {
    steps.append(.releaseUnblockedPin)
    return ObjectWaitBeginPlan(outcome: .ready(signals: signals), steps: steps)
  }

  guard mask != 0 else { return refuse(.invalidArgument) }

  steps.append(.reserveExactHandlePin)
  guard evidence.pinReserved else { return refuse(.badState) }

  steps.append(.resolveObjectWithWait)
  guard case .present = evidence.handle else {
    return releaseAndRefuse(evidence.handle.refusal ?? .internal)
  }

  steps.append(.attachObjectReferenceToPin)
  guard evidence.pinAttached else { return releaseAndRefuse(.badState) }

  steps.append(.validateMaskAgainstObjectKind)
  guard evidence.maskAdmittedForObjectKind else {
    return releaseAndRefuse(.invalidArgument)
  }

  steps.append(.sampleObjectSignalsBeforeQueue)
  if evidence.preQueueSignals & mask != 0 {
    return releaseAndReady(evidence.preQueueSignals)
  }

  steps.append(.sampleObjectSignalsInQueue)
  if evidence.firstQueueSignals & mask != 0 {
    return releaseAndReady(evidence.firstQueueSignals)
  }

  steps.append(.inspectDeadline)
  guard evidence.deadlineOpen else {
    steps.append(.releaseUnblockedPin)
    return ObjectWaitBeginPlan(outcome: .refused(.timeout), steps: steps)
  }

  steps.append(.inspectSleeperAndSerial)
  guard evidence.sleeperAndSerialAvailable else { return releaseAndRefuse(.badState) }

  steps.append(.appendWaiter)
  steps.append(.republishObjectSignalsInQueue)
  if evidence.republishedSignals & mask != 0 {
    steps.append(.retractUnpublishedWaiter)
    return releaseAndReady(evidence.republishedSignals)
  }

  steps.append(.publishSchedulerBlock)
  steps.append(.revalidateExactHandlePin)
  let cancelled = evidence.revalidation != .exactGenerationStillNamesObjectWithWait
  if cancelled { steps.append(.publishWaitCancellation) }
  return ObjectWaitBeginPlan(
    outcome: .blocked(
      ticketSerial: evidence.ticketSerial,
      cancellationPublishedBeforePark: cancelled),
    steps: steps)
}

// MARK: - Terminal completion

public enum ObjectWaitEndEvidence: Equatable, Sendable {
  case woken
  case timeout
  case cancelled
}

/// The exact publication snapshot retained for a woken ticket. Absence after
/// a woken terminal reason is corrupted queue evidence and therefore BadState;
/// the object is never resampled because a concurrent clear must not erase the
/// publication that satisfied the wait.
public typealias ObjectWaitWakeSnapshotEvidence = UInt32?

public enum ObjectWaitCompletionOutcome: Equatable, Sendable {
  case ready(signals: UInt32)
  case refused(SyscallErrorCode)
}

public enum ObjectWaitCompletionStep: Equatable, Sendable {
  case consumeTerminalWaitEnd
  case releaseExactObjectPin
  case mapTerminalReason
  case readWakePublicationSnapshot
}

public struct ObjectWaitCompletionPlan: Equatable, Sendable {
  public var outcome: ObjectWaitCompletionOutcome
  public var steps: [ObjectWaitCompletionStep]

  public init(outcome: ObjectWaitCompletionOutcome, steps: [ObjectWaitCompletionStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate terminal completion for the parked and split non-parking forms.
/// Pin release precedes reason mapping and is exactly the consumption edge;
/// repeated terminal consumption therefore finds no pin and is inert.
public func assessObjectWaitCompletionWire(
  end: ObjectWaitEndEvidence,
  wakeSnapshot: ObjectWaitWakeSnapshotEvidence
) -> ObjectWaitCompletionPlan {
  var steps: [ObjectWaitCompletionStep] = [
    .consumeTerminalWaitEnd, .releaseExactObjectPin, .mapTerminalReason,
  ]
  switch end {
  case .timeout:
    return ObjectWaitCompletionPlan(outcome: .refused(.timeout), steps: steps)
  case .cancelled:
    return ObjectWaitCompletionPlan(outcome: .refused(.cancelled), steps: steps)
  case .woken:
    steps.append(.readWakePublicationSnapshot)
    guard let signals = wakeSnapshot else {
      return ObjectWaitCompletionPlan(outcome: .refused(.badState), steps: steps)
    }
    return ObjectWaitCompletionPlan(outcome: .ready(signals: signals), steps: steps)
  }
}
