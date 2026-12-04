// The per-node lifecycle supervisor: candidate fallback (section 6.3),
// overrides (section 6.5), health evaluation (section 8.4) and the restart
// path (section 8.5). Pure decision logic: every effect on the world is an
// action the manager shell executes, so the supervisor is fully testable
// and never blocks.

/// The system's device policy for one node or driver (section 6.5). Only the
/// device maker for certified devices, or the user in developer mode, may
/// install these; installation itself is outside the supervisor.
public enum MatchOverride: Equatable, Sendable {
  /// The node is bound to exactly this driver, bypassing ranking.
  case pin(package: String, driver: String)
  /// The driver never matches this node.
  case exclude(package: String, driver: String)
  /// Generic class drivers outrank vendor drivers for this node.
  case preferGeneric
}

/// Apply overrides to the ranked candidate list (section 6.5): exclusions
/// are removed; a pin selects exactly the pinned driver and leaves no
/// fallback when that driver is absent, excluded or non-matching;
/// prefer-generic reverses the vendor advantage by ranking non-vendor
/// candidates first within the same specificity.
public func applyOverrides(
  _ candidates: [MatchCandidate], overrides: [MatchOverride]
) -> [MatchCandidate] {
  var result = candidates.filter { c in
    !overrides.contains { o in
      if case .exclude(let p, let d) = o { return c.package == p && c.driver == d }
      return false
    }
  }
  for o in overrides {
    if case .pin(let p, let d) = o {
      // A pin is an exact device-policy binding, not a preference. When the
      // pinned driver is absent, excluded or does not match, no other driver
      // may silently take the node instead.
      return result.filter { $0.package == p && $0.driver == d }
    }
  }
  if overrides.contains(.preferGeneric) {
    // Stable partition: non-vendor-constraining candidates first, each group
    // keeping its ranked order (DV-009).
    let generic = result.filter { !$0.dictionary.constrainsVendor }
    let vendor = result.filter { $0.dictionary.constrainsVendor }
    result = generic + vendor
  }
  return result
}

/// The health-check policy of section 8.4: the manager pings each driver's
/// bootstrap channel at the family's interval, and a driver that does not
/// answer within the interval twice in a row is hung.
public struct HealthPolicy: Equatable, Sendable {
  /// Milliseconds between pings. 2,000 by default; 500 for display, audio
  /// and input drivers.
  public let intervalMilliseconds: UInt64
  public init(families: [String]) {
    let fast = families.contains { $0 == "Display" || $0 == "Audio" || $0 == "Input" }
    intervalMilliseconds = fast ? 500 : 2_000
  }
}

/// What the supervisor needs the manager shell to do. Every action carries
/// enough identity for the shell to execute it without asking back.
public enum SupervisorAction: Equatable, Sendable {
  /// Launch the candidate and ask it to probe (section 8.1, 8.2).
  case probe(package: String, driver: String)
  /// Grant the slot and start the probed driver; restart carries the
  /// restart ordinal and whether the restart-state region survived.
  case start(restartOrdinal: UInt32)
  /// Ask the running driver to suspend to this target. The state transition
  /// is committed only when that exact driver call succeeds.
  case suspendDriver(NodePowerState)
  /// Ask the suspended driver to resume. The state transition is committed
  /// only when that exact driver call succeeds.
  case resumeDriver
  /// Stop the running or suspended driver process.
  case stopDriver
  /// Kill the hung or crashed driver process; the kernel teardown of
  /// Tarwin.md section 19.6 has already been requested by the shell.
  case killDriver
  /// Schedule the replacement's launch after this many milliseconds.
  case scheduleRestart(afterMilliseconds: UInt64)
  /// The node no longer has a runnable candidate: report `DeviceUnavailable`
  /// on its family endpoints and, for user-visible devices, notify once.
  case markUnavailable
  /// The node stays Discovered; report once at level Notice (section 6.3).
  case reportUnmatched
}

/// One serialized driver power call. The manager shell may transport the
/// call asynchronously; the supervisor never permits a second power mutation
/// to overlap it, because a late answer would otherwise be ambiguous.
private enum DriverPowerCall: Equatable, Sendable {
  case suspend(NodePowerState)
  case resume
}

/// The probe/start/restart decision machine for one node. The shell feeds
/// events; the supervisor answers with the state transition (validated by
/// the registry's section 8.3 table) plus the actions to perform. Nothing
/// here knows about processes, channels or time beyond monotonic stamps.
public struct NodeSupervisor: Equatable, Sendable {
  /// Registry identity of the node this machine supervises. It is part of
  /// every mandatory log event and prevents events of same-named devices from
  /// becoming ambiguous.
  public let node: UInt64
  public let stableID: StableNodeID
  public private(set) var state: NodeState = .discovered
  /// Candidates in ranked order with overrides already applied.
  public private(set) var candidates: [MatchCandidate]
  /// Index of the candidate currently probing or running.
  public private(set) var current: Int = 0
  public private(set) var budget = RestartBudget()
  /// The ordinal of the restart in flight or completed for the current
  /// candidate, for RestartInfo.count (section 8.2).
  public private(set) var restartOrdinal: UInt32 = 0
  /// Bounded pending log records. The manager shell drains this buffer after
  /// every supervisor call while executing that call's actions. Overflow is
  /// explicit; the machine never allocates without bound or blocks a device
  /// transition on the log transport.
  public private(set) var logEvents: [DeviceKitLogEvent] = []
  public private(set) var logOverflowed = false
  private var restartBeganAt: UInt64?
  private var restartCause: DeviceKitRestartCause?
  private var powerCall: DriverPowerCall?
  /// Whether section 8.7 removal has committed. This is deliberately not a
  /// second lifecycle state: the registry's Removed transition happens after
  /// the removal script's driver calls. The commitment is what makes work
  /// already in flight exact: probe, start, power and restart answers become
  /// inert, and a crash or hang can be killed without consuming the restart
  /// budget or launching a replacement for a device that is leaving.
  public private(set) var removalCommitted = false

  public init(node: UInt64, stableID: StableNodeID, candidates: [MatchCandidate]) {
    self.node = node
    self.stableID = stableID
    self.candidates = candidates
    if candidates.isEmpty {
      emit(.match, .notice, .matchFailure(.noDriver))
    }
  }

  /// Driver-supplied diagnostic text is untrusted input. Keep enough to be
  /// useful while making one malformed driver unable to grow the manager's
  /// pending log buffer without bound.
  private static func bounded(_ failure: DeviceKitProbeFailure) -> DeviceKitProbeFailure {
    guard case .declined(let reason) = failure, let reason, reason.count > 256 else {
      return failure
    }
    return .declined(reason: String(reason.prefix(256)))
  }

  private mutating func emit(
    _ category: DeviceKitLogCategory, _ level: DeviceKitLogLevel,
    _ payload: DeviceKitLogPayload
  ) {
    guard logEvents.count < 64 else {
      logOverflowed = true
      return
    }
    logEvents.append(
      DeviceKitLogEvent(
        category: category, level: level, node: node, stableID: stableID, payload: payload))
  }

  /// Drain the structured records generated since the previous drain. The
  /// shell writes them to subsystem `tessera.devicekit`; keeping transport
  /// outside this value type preserves its pure, testable decision boundary.
  public mutating func drainLogEvents() -> [DeviceKitLogEvent] {
    defer { logEvents.removeAll(keepingCapacity: true) }
    return logEvents
  }

  public var currentCandidate: MatchCandidate? {
    candidates.indices.contains(current) ? candidates[current] : nil
  }

  /// The transition table is the registry's: the supervisor never moves
  /// along a non-edge, it merely does not originate illegal moves.
  private mutating func move(_ to: NodeState) -> Bool {
    guard DeviceKitRegistry.permits(state, to) else { return false }
    state = to
    return true
  }

  /// A candidate exists for a discovered node (section 8.3 row 1). The shell
  /// calls this when the node's candidate list is first computed or changes
  /// while the node is unmatched.
  public mutating func candidateAvailable() -> [SupervisorAction] {
    guard !removalCommitted, state == .discovered, currentCandidate != nil else { return [] }
    guard move(.matching) else { return [] }
    let c = candidates[current]
    return [.probe(package: c.package, driver: c.driver)]
  }

  /// The probe accepted: launch and start the driver.
  public mutating func probeAccepted() -> [SupervisorAction] {
    guard !removalCommitted, state == .matching, move(.starting) else { return [] }
    return [.start(restartOrdinal: restartOrdinal)]
  }

  /// The probe declined or the probe driver failed to launch: stop it and
  /// try the next candidate; with none left the node returns to Discovered
  /// and is reported once at Notice (section 6.3).
  public mutating func probeDeclined(
    _ failure: DeviceKitProbeFailure = .declined(reason: nil)
  ) -> [SupervisorAction] {
    guard !removalCommitted, state == .matching || state == .starting else { return [] }
    if let candidate = currentCandidate {
      emit(
        .match, .notice,
        .matchFailure(
          .probeFailed(
            package: candidate.package, driver: candidate.driver,
            failure: Self.bounded(failure))))
    }
    return advanceOrUnmatch(fromProbe: true)
  }

  /// `start` failed: try the next candidate, or fail the node when none is
  /// left (section 8.3 row "Starting: start fails").
  public mutating func startFailed() -> [SupervisorAction] {
    guard !removalCommitted, state == .starting else { return [] }
    if let candidate = currentCandidate {
      emit(
        .launch, .error,
        .matchFailure(
          .startFailed(package: candidate.package, driver: candidate.driver)))
    }
    return advanceOrUnmatch(fromProbe: false)
  }

  /// `start` succeeded.
  public mutating func started() -> [SupervisorAction] {
    guard !removalCommitted, state == .starting, move(.running) else { return [] }
    return []
  }

  /// Ask the running driver to suspend (section 8.2). Only a non-On target
  /// is a suspend request; the registry transition itself is deliberately not
  /// made here because section 8.3 makes it conditional on the driver call's
  /// success. One call is outstanding at a time, so a late answer cannot be
  /// confused with a newer request.
  public mutating func requestSuspend(target: NodePowerState) -> [SupervisorAction] {
    guard !removalCommitted, state == .running, powerCall == nil, target != .on else { return [] }
    powerCall = .suspend(target)
    return [.suspendDriver(target)]
  }

  /// The exact outstanding suspend call succeeded. A stale success after a
  /// failure, restart or removal has no call to match and changes nothing.
  public mutating func suspendSucceeded() -> [SupervisorAction] {
    guard !removalCommitted, state == .running, case .suspend = powerCall else { return [] }
    powerCall = nil
    guard move(.suspended) else { return [] }
    return []
  }

  /// The exact outstanding suspend call failed. Section 8.3 has no failure
  /// edge: the device remains Running and power policy may evaluate it again
  /// later (DV-052).
  public mutating func suspendFailed() {
    guard !removalCommitted else { return }
    if case .suspend = powerCall { powerCall = nil }
  }

  /// Ask the suspended driver to resume. As with suspend, the Running edge
  /// belongs only to a successful driver call.
  public mutating func requestResume() -> [SupervisorAction] {
    guard !removalCommitted, state == .suspended, powerCall == nil else { return [] }
    powerCall = .resume
    return [.resumeDriver]
  }

  /// The exact outstanding resume call succeeded.
  public mutating func resumeSucceeded() -> [SupervisorAction] {
    guard !removalCommitted, state == .suspended, powerCall == .resume else { return [] }
    powerCall = nil
    guard move(.running) else { return [] }
    return []
  }

  /// The exact outstanding resume call failed. The node remains Suspended;
  /// the manager may retry resume rather than guessing the device state
  /// (DV-052).
  public mutating func resumeFailed() {
    guard !removalCommitted else { return }
    if powerCall == .resume { powerCall = nil }
  }

  private mutating func advanceOrUnmatch(fromProbe: Bool) -> [SupervisorAction] {
    if current + 1 < candidates.count {
      current += 1
      budget.reset()
      restartOrdinal = 0
      // Starting falls back to Matching for the next candidate; a decline in
      // Matching stays in Matching. Both probe the next candidate.
      if state == .starting {
        guard move(.matching) else { return [] }
      }
      let c = candidates[current]
      return [.stopDriver, .probe(package: c.package, driver: c.driver)]
    }
    if fromProbe || state == .matching {
      guard move(.discovered) else { return [] }
      return [.stopDriver, .reportUnmatched]
    }
    guard move(.failed) else { return [] }
    return [.stopDriver, .markUnavailable]
  }

  /// Driver crash or watchdog-declared hang in Running or Suspended
  /// (section 8.3): the kernel quiesces and resets the device, the manager
  /// restarts with backoff. Returns empty when the budget is already
  /// exhausted handling.
  public mutating func driverFailed(
    at now: UInt64, cause: DeviceKitRestartCause
  ) -> [SupervisorAction] {
    if removalCommitted {
      // Removal owns the termination now. The shell still receives the
      // idempotent kill a hang needs, but the dead instance neither moves
      // the lifecycle nor consumes the restart budget of a device that is
      // already leaving the machine (DV-165).
      guard state == .running || state == .suspended else { return [] }
      return [.killDriver]
    }
    guard state == .running || state == .suspended || state == .restarting else { return [] }
    if state != .restarting {
      guard move(.restarting) else { return [] }
    }
    restartBeganAt = now
    restartCause = cause
    // A power answer belongs to the process instance that crashed or hung;
    // the replacement must never consume it as evidence for its own state.
    powerCall = nil
    switch budget.recordFailure(at: now) {
    case .restart(let delay):
      restartOrdinal &+= 1
      return [.killDriver, .scheduleRestart(afterMilliseconds: delay)]
    case .exhausted:
      guard move(.failed) else { return [] }
      emit(.restart, .error, .restartBudgetExhausted(cause: cause, failures: budget.count))
      // The next matching driver is tried after budget exhaustion
      // (section 8.5.4); the node itself is Failed for this candidate, and
      // the shell re-enters matching with the candidate list advanced.
      return [.killDriver, .markUnavailable]
    }
  }

  /// The backoff timer fired: start the replacement instance.
  public mutating func restartDue() -> [SupervisorAction] {
    guard !removalCommitted, state == .restarting else { return [] }
    return [.start(restartOrdinal: restartOrdinal)]
  }

  /// The replacement instance launched for the restart path refused or
  /// failed `start`. That is another failure of the same candidate, not a
  /// successful restart and not a new matching round: it consumes the same
  /// section 8.5.4 budget and is retried through the same backoff ladder
  /// (DV-061). The original crash/hang timestamp remains the start of the
  /// service outage used for the eventual DK-0010 duration.
  public mutating func restartStartFailed(at now: UInt64) -> [SupervisorAction] {
    guard !removalCommitted, state == .restarting else { return [] }
    if let candidate = currentCandidate {
      emit(
        .launch, .error,
        .matchFailure(
          .startFailed(package: candidate.package, driver: candidate.driver)))
    }
    powerCall = nil
    switch budget.recordFailure(at: now) {
    case .restart(let delay):
      restartOrdinal &+= 1
      return [.stopDriver, .scheduleRestart(afterMilliseconds: delay)]
    case .exhausted:
      guard move(.failed) else { return [] }
      emit(
        .restart, .error,
        .restartBudgetExhausted(cause: .startFailure, failures: budget.count))
      return [.stopDriver, .markUnavailable]
    }
  }

  /// The replacement instance started successfully (section 8.3 row
  /// "Restarting: new instance started").
  public mutating func restartSucceeded(at now: UInt64) -> [SupervisorAction] {
    guard !removalCommitted, state == .restarting, move(.running) else { return [] }
    let began = restartBeganAt ?? now
    let duration = now >= began ? now - began : UInt64.max
    emit(
      .restart, .info,
      .restart(
        cause: restartCause ?? .unknown, durationMilliseconds: duration,
        ordinal: restartOrdinal))
    restartBeganAt = nil
    restartCause = nil
    return []
  }

  /// After budget exhaustion the shell advances to the next candidate: the
  /// node re-enters matching when one remains, because section 8.5.4
  /// requires trying the next driver even though the table does not list
  /// the edge (DV-010).
  public mutating func tryNextCandidateAfterFailure() -> [SupervisorAction] {
    guard !removalCommitted, state == .failed, current + 1 < candidates.count else { return [] }
    current += 1
    budget.reset()
    restartOrdinal = 0
    guard move(.matching) else { return [] }
    let c = candidates[current]
    return [.probe(package: c.package, driver: c.driver)]
  }

  /// Commit removal before the first section 8.7 driver call for this node.
  /// Removal has no cancel operation, so this is one-way and idempotent. It
  /// is intentionally separate from `removed`: the visible lifecycle reaches
  /// Removed only after the script, while failure ownership changes before
  /// the first asynchronous prepare or stop call can race a crash, hang,
  /// restart timer or in-flight start answer.
  public mutating func commitRemoval() {
    removalCommitted = true
    powerCall = nil
    restartBeganAt = nil
    restartCause = nil
  }

  /// Device removal in any state ends supervision (section 8.3 row "Any").
  public mutating func removed() -> [SupervisorAction] {
    guard move(.removed) else { return [] }
    powerCall = nil
    return [.stopDriver]
  }
}
