import TarwinSyscallExact

/// Independent mutable-evidence oracle for `Object.waitAsync` after the
/// fixed UInt32 mask and closed Once/Repeat/Edge option have been validated.
/// EX-155, EX-216, EX-283, OW-001, OW-003, OW-005 and RV-017 together define
/// one atomic submission edge: object and destination-port capabilities are
/// proved before fixed storage is published, the exact revocation route is
/// reserved and revalidated at the object-lock linearization point, observer
/// and completion capacity are proved before publication, and every refusal
/// rolls back exactly the storage already acquired. This file models those
/// facts without importing the object or IPC implementations under test.

public enum ObjectWaitAsyncWireMode: UInt64, Equatable, Sendable {
  case once = 0
  case repeating = 1
  case edge = 2
}

/// What the source-handle lookup proved. The lookup deliberately uses kind
/// zero, so WrongType cannot occur there; object-kind signal vocabulary is a
/// later fact of the object that was found.
public enum ObjectWaitAsyncObjectEvidence: Equatable, Sendable {
  case missing
  case lackingWait
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .lackingWait: .accessDenied
    case .present: nil
    }
  }
}

/// What the destination-handle lookup proved. Unlike the source lookup this
/// is an exact Port type lookup with Write authority.
public enum ObjectWaitAsyncPortEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingWrite
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .wrongType: .wrongType
    case .lackingWrite: .accessDenied
    case .present: nil
    }
  }
}

/// Production object-space and router evidence for the exact pinned object.
/// Missing or contradictory registration is corruption evidence, never a
/// user-handle outcome, because the pinned object reached admission through a
/// live capability.
public enum ObjectWaitAsyncRegistrationEvidence: Equatable, Sendable {
  case registered
  case missingObjectRegistration
  case missingRouter
  case mismatchedObjectRegistration
}

public enum ObjectWaitAsyncRouteEvidence: Equatable, Sendable {
  case admitted
  case capacity
  case objectMismatch
  case invalid
}

/// Evidence supplied to one submission. `currentSignals` is the word visible
/// under the exact object lock at the arming linearization point. Capacity
/// booleans cover both halves of their fixed resource: an observer slot plus
/// serial, and one destination-port completion reservation.
public struct ObjectWaitAsyncArmEvidence: Equatable, Sendable {
  public var object: ObjectWaitAsyncObjectEvidence
  public var maskAdmittedForObjectKind: Bool
  public var port: ObjectWaitAsyncPortEvidence
  public var registration: ObjectWaitAsyncRegistrationEvidence
  public var route: ObjectWaitAsyncRouteEvidence
  public var exactGenerationStillPublished: Bool
  public var observerSlotAndSerialAvailable: Bool
  public var portCompletionReservationAvailable: Bool
  public var currentSignals: UInt32

  public init(
    object: ObjectWaitAsyncObjectEvidence,
    maskAdmittedForObjectKind: Bool,
    port: ObjectWaitAsyncPortEvidence,
    registration: ObjectWaitAsyncRegistrationEvidence,
    route: ObjectWaitAsyncRouteEvidence,
    exactGenerationStillPublished: Bool,
    observerSlotAndSerialAvailable: Bool,
    portCompletionReservationAvailable: Bool,
    currentSignals: UInt32
  ) {
    self.object = object
    self.maskAdmittedForObjectKind = maskAdmittedForObjectKind
    self.port = port
    self.registration = registration
    self.route = route
    self.exactGenerationStillPublished = exactGenerationStillPublished
    self.observerSlotAndSerialAvailable = observerSlotAndSerialAvailable
    self.portCompletionReservationAvailable = portCompletionReservationAvailable
    self.currentSignals = currentSignals
  }
}

/// The wire-visible state of one successfully armed observer. `portToken` is
/// opaque identity evidence for the pinned destination, never authority by
/// itself. `observed` is the edge mode's level snapshot, while `pending` is
/// the union of rises hidden behind a completion already in flight.
public struct ObjectWaitAsyncObserverWireState: Equatable, Sendable {
  public var mode: ObjectWaitAsyncWireMode
  public var mask: UInt32
  public var observed: UInt32
  public var pending: UInt32
  public var completionInFlight: Bool
  public var armed: Bool
  public var portToken: UInt64
  public var key: UInt64

  public init(
    mode: ObjectWaitAsyncWireMode,
    mask: UInt32,
    observed: UInt32 = 0,
    pending: UInt32 = 0,
    completionInFlight: Bool = false,
    armed: Bool = true,
    portToken: UInt64,
    key: UInt64
  ) {
    self.mode = mode
    self.mask = mask
    self.observed = observed
    self.pending = pending
    self.completionInFlight = completionInFlight
    self.armed = armed
    self.portToken = portToken
    self.key = key
  }
}

public enum ObjectWaitAsyncArmOutcome: Equatable, Sendable {
  case armed(deliveredSignals: UInt32?)
  case completed(signals: UInt32)
  case refused(SyscallErrorCode)
}

public enum ObjectWaitAsyncArmStep: Equatable, Sendable {
  case validateFixedMaskAndOption
  case resolveObjectWithWait
  case validateMaskAgainstObjectKind
  case resolveDestinationPortWithWrite
  case pinDestinationPort
  case selectRegisteredObjectObserverState
  case enterExactObjectLock
  case reserveExactRevocationRoute
  case revalidateExactHandleGeneration
  case inspectObserverSlotAndSerial
  case reservePortCompletion
  case publishObserver
  case sampleObjectSignalsAtArm
  case removeSatisfiedOnceObserver
  case settleTerminalObserverRoute
  case deliverArmCompletion
  case rollbackRevocationRoute
  case leaveExactObjectLock
  case unpinDestinationPort
}

public struct ObjectWaitAsyncArmPlan: Equatable, Sendable {
  public var outcome: ObjectWaitAsyncArmOutcome
  public var steps: [ObjectWaitAsyncArmStep]
  public var observer: ObjectWaitAsyncObserverWireState?

  public init(
    outcome: ObjectWaitAsyncArmOutcome,
    steps: [ObjectWaitAsyncArmStep],
    observer: ObjectWaitAsyncObserverWireState?
  ) {
    self.outcome = outcome
    self.steps = steps
    self.observer = observer
  }
}

/// Evaluate one fixed-shape-valid submission. The object half is proved
/// before the destination port because the generic object plane owns kind-
/// specific mask admission; the port is then pinned before the object lock so
/// no port lock is needed to establish capability. Inside the exact object
/// lock the revocation route is reserved first and the same handle generation
/// is revalidated before fixed observer or completion capacity is consumed.
/// Capacity inspection is nonmutating, so a capacity refusal has no half-
/// published observer or completion reservation to roll back; the reserved
/// route is still rolled back before the object lock and port pin leave.
///
/// An immediately satisfied Once observer is appended and removed inside the
/// same object-lock edge. Its terminal route settlement is ordered before the
/// signal completion is delivered, so the completion can never outlive the
/// capability accounting that made it terminal. Repeat and Edge observers
/// remain armed and keep both their route and port pin. Edge mode snapshots
/// the arming level rather than treating initially asserted bits as rises.
public func assessObjectWaitAsyncArmWire(
  mask: UInt32,
  mode: ObjectWaitAsyncWireMode,
  portToken: UInt64,
  key: UInt64,
  evidence: ObjectWaitAsyncArmEvidence
) -> ObjectWaitAsyncArmPlan {
  var steps: [ObjectWaitAsyncArmStep] = [.validateFixedMaskAndOption]

  func plan(_ outcome: ObjectWaitAsyncArmOutcome, observer: ObjectWaitAsyncObserverWireState? = nil)
    -> ObjectWaitAsyncArmPlan
  {
    ObjectWaitAsyncArmPlan(outcome: outcome, steps: steps, observer: observer)
  }

  func leaveAndUnpinThenRefuse(_ error: SyscallErrorCode) -> ObjectWaitAsyncArmPlan {
    steps.append(.leaveExactObjectLock)
    steps.append(.unpinDestinationPort)
    return plan(.refused(error))
  }

  steps.append(.resolveObjectWithWait)
  guard case .present = evidence.object else {
    return plan(.refused(evidence.object.refusal ?? .internal))
  }

  steps.append(.validateMaskAgainstObjectKind)
  guard evidence.maskAdmittedForObjectKind else {
    return plan(.refused(.invalidArgument))
  }

  steps.append(.resolveDestinationPortWithWrite)
  guard case .present = evidence.port else {
    return plan(.refused(evidence.port.refusal ?? .internal))
  }

  steps.append(.pinDestinationPort)
  steps.append(.selectRegisteredObjectObserverState)
  switch evidence.registration {
  case .registered, .missingRouter:
    break
  case .missingObjectRegistration, .mismatchedObjectRegistration:
    steps.append(.unpinDestinationPort)
    return plan(.refused(.internal))
  }

  steps.append(.enterExactObjectLock)
  guard evidence.registration != .missingRouter else {
    return leaveAndUnpinThenRefuse(.internal)
  }
  steps.append(.reserveExactRevocationRoute)
  switch evidence.route {
  case .admitted:
    break
  case .capacity:
    return leaveAndUnpinThenRefuse(.outOfMemory)
  case .objectMismatch, .invalid:
    return leaveAndUnpinThenRefuse(.internal)
  }

  steps.append(.revalidateExactHandleGeneration)
  guard evidence.exactGenerationStillPublished else {
    steps.append(.rollbackRevocationRoute)
    return leaveAndUnpinThenRefuse(.invalidHandle)
  }

  steps.append(.inspectObserverSlotAndSerial)
  guard evidence.observerSlotAndSerialAvailable else {
    steps.append(.rollbackRevocationRoute)
    return leaveAndUnpinThenRefuse(.outOfMemory)
  }

  steps.append(.reservePortCompletion)
  guard evidence.portCompletionReservationAvailable else {
    steps.append(.rollbackRevocationRoute)
    return leaveAndUnpinThenRefuse(.outOfMemory)
  }

  steps.append(.publishObserver)
  steps.append(.sampleObjectSignalsAtArm)
  let asserted = evidence.currentSignals & mask

  switch mode {
  case .once:
    if asserted != 0 {
      steps.append(.removeSatisfiedOnceObserver)
      steps.append(.settleTerminalObserverRoute)
      steps.append(.deliverArmCompletion)
      steps.append(.leaveExactObjectLock)
      steps.append(.unpinDestinationPort)
      return plan(.completed(signals: asserted))
    }
  case .repeating:
    if asserted != 0 {
      steps.append(.deliverArmCompletion)
      steps.append(.leaveExactObjectLock)
      let observer = ObjectWaitAsyncObserverWireState(
        mode: mode, mask: mask, observed: 0, pending: 0,
        completionInFlight: true, armed: true,
        portToken: portToken, key: key)
      return plan(.armed(deliveredSignals: asserted), observer: observer)
    }
  case .edge:
    break
  }

  steps.append(.leaveExactObjectLock)
  let observed = mode == .edge ? asserted : 0
  let observer = ObjectWaitAsyncObserverWireState(
    mode: mode, mask: mask, observed: observed, pending: 0,
    completionInFlight: false, armed: true,
    portToken: portToken, key: key)
  return plan(.armed(deliveredSignals: nil), observer: observer)
}

// MARK: - Signal publication and consumption

public struct ObjectWaitAsyncPostedCompletion: Equatable, Sendable {
  public var observerIndex: Int
  public var portToken: UInt64
  public var key: UInt64
  public var signals: UInt32
  public var terminal: Bool

  public init(
    observerIndex: Int,
    portToken: UInt64,
    key: UInt64,
    signals: UInt32,
    terminal: Bool
  ) {
    self.observerIndex = observerIndex
    self.portToken = portToken
    self.key = key
    self.signals = signals
    self.terminal = terminal
  }
}

public enum ObjectWaitAsyncPublicationStep: Equatable, Sendable {
  case evaluateObserversInArmingOrder
  case completeTerminalOnce(Int)
  case gateRepeatingCompletion(Int)
  case accumulatePendingEdge(Int)
  case postCompletion(Int)
}

public struct ObjectWaitAsyncPublicationPlan: Equatable, Sendable {
  public var observers: [ObjectWaitAsyncObserverWireState]
  public var completions: [ObjectWaitAsyncPostedCompletion]
  public var steps: [ObjectWaitAsyncPublicationStep]

  public init(
    observers: [ObjectWaitAsyncObserverWireState],
    completions: [ObjectWaitAsyncPostedCompletion],
    steps: [ObjectWaitAsyncPublicationStep]
  ) {
    self.observers = observers
    self.completions = completions
    self.steps = steps
  }
}

/// Evaluate one object signal publication over observer slots in arming
/// order. Once waits are level-triggered and terminal. Repeating waits are
/// level-triggered but have at most one completion in flight. Edge waits
/// report only rising bits; rises behind an in-flight completion accumulate
/// as event evidence in `pending` rather than becoming independent packets.
/// Clearing a level never erases pending edge evidence.
public func assessObjectWaitAsyncPublicationWire(
  observers input: [ObjectWaitAsyncObserverWireState],
  publishedSignals: UInt32
) -> ObjectWaitAsyncPublicationPlan {
  var observers = input
  var completions: [ObjectWaitAsyncPostedCompletion] = []
  var steps: [ObjectWaitAsyncPublicationStep] = [.evaluateObserversInArmingOrder]

  for index in observers.indices where observers[index].armed {
    let asserted = publishedSignals & observers[index].mask
    switch observers[index].mode {
    case .once:
      guard asserted != 0 else { continue }
      observers[index].armed = false
      steps.append(.completeTerminalOnce(index))
      steps.append(.postCompletion(index))
      completions.append(ObjectWaitAsyncPostedCompletion(
        observerIndex: index,
        portToken: observers[index].portToken,
        key: observers[index].key,
        signals: asserted,
        terminal: true))
    case .repeating:
      guard asserted != 0, !observers[index].completionInFlight else { continue }
      observers[index].completionInFlight = true
      steps.append(.gateRepeatingCompletion(index))
      steps.append(.postCompletion(index))
      completions.append(ObjectWaitAsyncPostedCompletion(
        observerIndex: index,
        portToken: observers[index].portToken,
        key: observers[index].key,
        signals: asserted,
        terminal: false))
    case .edge:
      let rising = asserted & ~observers[index].observed
      observers[index].observed = asserted
      guard rising != 0 else { continue }
      if observers[index].completionInFlight {
        observers[index].pending |= rising
        steps.append(.accumulatePendingEdge(index))
      } else {
        observers[index].completionInFlight = true
        steps.append(.postCompletion(index))
        completions.append(ObjectWaitAsyncPostedCompletion(
          observerIndex: index,
          portToken: observers[index].portToken,
          key: observers[index].key,
          signals: rising,
          terminal: false))
      }
    }
  }

  return ObjectWaitAsyncPublicationPlan(
    observers: observers, completions: completions, steps: steps)
}

public enum ObjectWaitAsyncAcknowledgementOutcome: Equatable, Sendable {
  case stale
  case acknowledged(delivered: Bool)
}

public enum ObjectWaitAsyncAcknowledgementStep: Equatable, Sendable {
  case validateLiveCompletionInFlight
  case clearConsumptionGate
  case evaluateRepeatingLevel
  case consumePendingEdgeUnion
  case postCompletion
}

public struct ObjectWaitAsyncAcknowledgementPlan: Equatable, Sendable {
  public var outcome: ObjectWaitAsyncAcknowledgementOutcome
  public var observer: ObjectWaitAsyncObserverWireState
  public var completion: ObjectWaitAsyncPostedCompletion?
  public var steps: [ObjectWaitAsyncAcknowledgementStep]

  public init(
    outcome: ObjectWaitAsyncAcknowledgementOutcome,
    observer: ObjectWaitAsyncObserverWireState,
    completion: ObjectWaitAsyncPostedCompletion?,
    steps: [ObjectWaitAsyncAcknowledgementStep]
  ) {
    self.outcome = outcome
    self.observer = observer
    self.completion = completion
    self.steps = steps
  }
}

/// Acknowledge userspace taking one multi-shot completion. The route and
/// observer stay armed; only the consumption gate moves. A repeating observer
/// reevaluates the live level, while an edge observer publishes exactly the
/// union accumulated behind the completion just taken. Once observers,
/// disarmed slots, duplicate acknowledgements and acknowledgements with no
/// completion in flight are stale and mutate nothing.
public func assessObjectWaitAsyncCompletionTakenWire(
  observer input: ObjectWaitAsyncObserverWireState,
  currentSignals: UInt32,
  observerIndex: Int = 0
) -> ObjectWaitAsyncAcknowledgementPlan {
  var observer = input
  var steps: [ObjectWaitAsyncAcknowledgementStep] = [.validateLiveCompletionInFlight]
  guard observer.armed, observer.completionInFlight, observer.mode != .once else {
    return ObjectWaitAsyncAcknowledgementPlan(
      outcome: .stale, observer: observer, completion: nil, steps: steps)
  }

  steps.append(.clearConsumptionGate)
  observer.completionInFlight = false
  let signals: UInt32
  switch observer.mode {
  case .once:
    return ObjectWaitAsyncAcknowledgementPlan(
      outcome: .stale, observer: input, completion: nil,
      steps: [.validateLiveCompletionInFlight])
  case .repeating:
    steps.append(.evaluateRepeatingLevel)
    signals = currentSignals & observer.mask
  case .edge:
    steps.append(.consumePendingEdgeUnion)
    signals = observer.pending
    if signals != 0 { observer.pending = 0 }
  }

  guard signals != 0 else {
    return ObjectWaitAsyncAcknowledgementPlan(
      outcome: .acknowledged(delivered: false), observer: observer,
      completion: nil, steps: steps)
  }

  observer.completionInFlight = true
  steps.append(.postCompletion)
  let completion = ObjectWaitAsyncPostedCompletion(
    observerIndex: observerIndex,
    portToken: observer.portToken,
    key: observer.key,
    signals: signals,
    terminal: false)
  return ObjectWaitAsyncAcknowledgementPlan(
    outcome: .acknowledged(delivered: true), observer: observer,
    completion: completion, steps: steps)
}

// MARK: - Cancellation ownership

public enum ObjectWaitAsyncCancellationStep: Equatable, Sendable {
  case cancelExactObserver
  case settleObserverRevocationRoute
  case releasePortReservationAsCancellation
  case keepInFlightCompletionAsTerminalEvidence
  case unpinDestinationPort
}

public struct ObjectWaitAsyncCancellationPlan: Equatable, Sendable {
  public var observer: ObjectWaitAsyncObserverWireState
  public var cancellationCompletion: Bool
  public var steps: [ObjectWaitAsyncCancellationStep]

  public init(
    observer: ObjectWaitAsyncObserverWireState,
    cancellationCompletion: Bool,
    steps: [ObjectWaitAsyncCancellationStep]
  ) {
    self.observer = observer
    self.cancellationCompletion = cancellationCompletion
    self.steps = steps
  }
}

/// Cancellation through exact-handle close, replacement withdrawal of Wait,
/// explicit operation cancellation or object destruction disarms the observer
/// and settles its route exactly once. When no completion is in flight the
/// port reservation owns the terminal Cancelled completion. When a signal
/// completion already occupies the consumption gate that queued completion is
/// the terminal user-visible evidence instead; cancellation must not
/// synthesize a second terminal packet. The destination pin is released only
/// after the port-side ownership decision.
public func assessObjectWaitAsyncCancellationWire(
  observer input: ObjectWaitAsyncObserverWireState
) -> ObjectWaitAsyncCancellationPlan {
  var observer = input
  observer.armed = false
  observer.pending = 0
  var steps: [ObjectWaitAsyncCancellationStep] = [
    .cancelExactObserver, .settleObserverRevocationRoute,
  ]
  let cancellationCompletion = !observer.completionInFlight
  if cancellationCompletion {
    steps.append(.releasePortReservationAsCancellation)
  } else {
    steps.append(.keepInFlightCompletionAsTerminalEvidence)
  }
  observer.completionInFlight = false
  steps.append(.unpinDestinationPort)
  return ObjectWaitAsyncCancellationPlan(
    observer: observer,
    cancellationCompletion: cancellationCompletion,
    steps: steps)
}
