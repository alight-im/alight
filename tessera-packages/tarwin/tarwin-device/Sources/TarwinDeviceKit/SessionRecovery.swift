// Family-client session recovery across transparent driver restart
// (DeviceKit.md section 8.5.3). Pure decision logic: the family client
// library owns its protocol, endpoint transport, session objects and the
// application's stream queue. This machine fixes the ordering and identity
// rules that make a driver replacement invisible without replaying a stale
// endpoint generation or losing the mandatory data-gap report.

/// One piece of family session state that must exist again before normal
/// data flow resumes. The family supplies these in its own dependency order;
/// the recovery machine never reorders them because a family may require a
/// stream format before the handle or subscription that consumes it.
public enum FamilySessionItem: Equatable, Hashable, Sendable {
  case streamFormat(UInt64)
  case openHandle(UInt64)
  case subscription(UInt64)

  public var identifier: UInt64 {
    switch self {
    case .streamFormat(let id), .openHandle(let id), .subscription(let id): id
    }
  }

  public var stream: UInt64? {
    guard case .streamFormat(let id) = self else { return nil }
    return id
  }
}

/// The session inventory captured when a replacement endpoint appears. The
/// family client library serializes application mutations behind recovery, so
/// this snapshot cannot be invalidated by a close or reconfiguration while it
/// is being replayed (DV-053).
public struct FamilySessionRecoveryPlan: Equatable, Sendable {
  public let steps: [FamilySessionItem]
  /// Streams that must receive exactly one gap indication after every state
  /// step and before normal data flow resumes. Sorted ascending for a
  /// deterministic cross-stream order; the relative order carries no meaning.
  public let gapStreams: [UInt64]

  public init?(steps: [FamilySessionItem], gapStreams: [UInt64]) {
    // No independent cardinality cap exists here: entries are the client's
    // already admitted session objects, whose family protocol and job limits
    // bound their creation. Rejecting a valid large session would make an
    // otherwise recoverable device unavailable.
    var seen: Set<FamilySessionItem> = []
    var streams: Set<UInt64> = []
    for step in steps {
      guard step.identifier != 0, seen.insert(step).inserted else { return nil }
      if let stream = step.stream { streams.insert(stream) }
    }
    var gapSeen: Set<UInt64> = []
    for stream in gapStreams {
      guard stream != 0, streams.contains(stream), gapSeen.insert(stream).inserted else {
        return nil
      }
    }
    self.steps = steps
    self.gapStreams = gapStreams.sorted()
  }
}

public enum FamilySessionStepResult: Equatable, Sendable {
  /// The operation is known to have happened exactly once.
  case success
  /// The answer was lost or the operation may have happened. The same
  /// idempotent operation is retried; the family wire protocol must make that
  /// retry safe (DV-053).
  case uncertain
  /// The replacement definitely refused the operation. That driver instance
  /// cannot provide transparent recovery and is restarted rather than making
  /// the application failure visible.
  case rejected
}

public enum FamilySessionRecoveryAction: Equatable, Sendable {
  /// Close exactly this endpoint generation. Close is idempotent; it is also
  /// emitted when a connect or restoration answer was uncertain and the
  /// instance subsequently failed.
  case closeEndpoint(generation: UInt64)
  case connectEndpoint(generation: UInt64)
  case restore(item: FamilySessionItem, generation: UInt64)
  /// Ask the manager/health path to replace an instance that rejected a
  /// mandatory restore operation. This is not an application-visible error.
  case requestDriverRestart(generation: UInt64)
  case signalOverrun(stream: UInt64, generation: UInt64)
  /// Recovery is complete; queued application operations may resume.
  case resumeSession(generation: UInt64)
  /// The device is gone. This is the only terminal application-visible
  /// failure this machine emits.
  case reportDeviceRemoved
}

private enum FamilySessionRecoveryState: Equatable, Sendable {
  case running(generation: UInt64)
  case awaitingReplacement(failedGeneration: UInt64)
  case connecting(generation: UInt64)
  case restoring(generation: UInt64)
  case signaling(generation: UInt64)
  case removed
}

/// Serialized recovery machine for one client session. Generation identities
/// are the manager endpoint generations: a replacement must be strictly newer
/// than the failed instance, so a late answer from an old process can never
/// advance the new recovery. The caller serializes every method; callbacks
/// are effects to execute, not reentrant state changes.
public struct FamilySessionRecovery: Equatable, Sendable {
  private var state: FamilySessionRecoveryState
  private var plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
  private var stepIndex = 0
  private var gapIndex = 0

  public init?(currentGeneration: UInt64) {
    guard currentGeneration != 0 else { return nil }
    state = .running(generation: currentGeneration)
  }

  public var isRunning: Bool {
    if case .running = state { return true }
    return false
  }

  public var isRemoved: Bool { state == .removed }

  private var activeGeneration: UInt64? {
    switch state {
    case .running(let generation), .connecting(let generation),
      .restoring(let generation), .signaling(let generation):
      generation
    case .awaitingReplacement, .removed:
      nil
    }
  }

  /// The current driver instance terminated or was declared hung. Everything
  /// recovered so far belongs to that instance alone; a later replacement
  /// starts at the first session-state step even if an uncertain answer means
  /// some state was installed before the failure.
  public mutating func driverFailed(generation: UInt64) -> [FamilySessionRecoveryAction] {
    guard activeGeneration == generation else { return [] }
    state = .awaitingReplacement(failedGeneration: generation)
    plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
    stepIndex = 0
    gapIndex = 0
    return [.closeEndpoint(generation: generation)]
  }

  /// A replacement endpoint is available. `plan` is captured now, after any
  /// application state changes that were already accepted before recovery
  /// began; those mutations are then serialized behind the recovery machine.
  public mutating func replacementAvailable(
    generation: UInt64, plan: FamilySessionRecoveryPlan
  ) -> [FamilySessionRecoveryAction] {
    guard case .awaitingReplacement(let failed) = state,
      generation != 0, generation > failed
    else { return [] }
    self.plan = plan
    stepIndex = 0
    gapIndex = 0
    state = .connecting(generation: generation)
    return [.connectEndpoint(generation: generation)]
  }

  private mutating func abandonRejectedReplacement(
    generation: UInt64, closeEndpoint: Bool
  ) -> [FamilySessionRecoveryAction] {
    state = .awaitingReplacement(failedGeneration: generation)
    plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
    stepIndex = 0
    gapIndex = 0
    var actions: [FamilySessionRecoveryAction] = []
    if closeEndpoint { actions.append(.closeEndpoint(generation: generation)) }
    actions.append(.requestDriverRestart(generation: generation))
    return actions
  }

  private mutating func nextRecoveryAction(
    generation: UInt64
  ) -> [FamilySessionRecoveryAction] {
    if stepIndex < plan.steps.count {
      state = .restoring(generation: generation)
      return [.restore(item: plan.steps[stepIndex], generation: generation)]
    }
    if gapIndex < plan.gapStreams.count {
      state = .signaling(generation: generation)
      return [.signalOverrun(stream: plan.gapStreams[gapIndex], generation: generation)]
    }
    state = .running(generation: generation)
    return [.resumeSession(generation: generation)]
  }

  /// Consume the exact connect answer for the outstanding generation. A
  /// mismatched or late answer is ignored. An uncertain attempt is retried by
  /// returning the same idempotent connect action; the caller applies its
  /// normal backoff rather than overlapping attempts.
  public mutating func connectFinished(
    generation: UInt64, result: FamilySessionStepResult
  ) -> [FamilySessionRecoveryAction] {
    guard state == .connecting(generation: generation) else { return [] }
    switch result {
    case .success:
      return nextRecoveryAction(generation: generation)
    case .uncertain:
      return [.connectEndpoint(generation: generation)]
    case .rejected:
      return abandonRejectedReplacement(generation: generation, closeEndpoint: false)
    }
  }

  /// Consume the exact answer for the current restoration step. A definite
  /// refusal means the replacement cannot satisfy transparent restart; it is
  /// itself replaced. An uncertain answer repeats exactly the same idempotent
  /// step, never the next one.
  public mutating func restoreFinished(
    item: FamilySessionItem, generation: UInt64, result: FamilySessionStepResult
  ) -> [FamilySessionRecoveryAction] {
    guard state == .restoring(generation: generation), stepIndex < plan.steps.count,
      plan.steps[stepIndex] == item
    else { return [] }
    switch result {
    case .success:
      stepIndex += 1
      return nextRecoveryAction(generation: generation)
    case .uncertain:
      return [.restore(item: item, generation: generation)]
    case .rejected:
      return abandonRejectedReplacement(generation: generation, closeEndpoint: true)
    }
  }

  /// Record delivery of the current stream gap indication. The indication is
  /// ordered after all session state restoration and before `.resumeSession`;
  /// a false answer means the client queue did not accept it yet and the same
  /// stream remains at the frontier, so the gap cannot be lost or duplicated.
  public mutating func overrunSignaled(
    stream: UInt64, generation: UInt64, delivered: Bool
  ) -> [FamilySessionRecoveryAction] {
    guard state == .signaling(generation: generation), gapIndex < plan.gapStreams.count,
      plan.gapStreams[gapIndex] == stream
    else { return [] }
    guard delivered else {
      return [.signalOverrun(stream: stream, generation: generation)]
    }
    gapIndex += 1
    return nextRecoveryAction(generation: generation)
  }

  /// The device is gone. Replacement state is discarded and the session ends
  /// with DeviceRemoved; this is the only application-visible terminal result
  /// permitted by section 8.5.3.
  public mutating func deviceRemoved() -> [FamilySessionRecoveryAction] {
    guard state != .removed else { return [] }
    let generation = activeGeneration
    state = .removed
    plan = FamilySessionRecoveryPlan(steps: [], gapStreams: [])!
    stepIndex = 0
    gapIndex = 0
    var actions: [FamilySessionRecoveryAction] = []
    if let generation { actions.append(.closeEndpoint(generation: generation)) }
    actions.append(.reportDeviceRemoved)
    return actions
  }
}
