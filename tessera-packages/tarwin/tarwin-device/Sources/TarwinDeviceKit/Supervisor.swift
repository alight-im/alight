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
/// are removed; a pin selects exactly the pinned driver when it is installed
/// and matches at all; prefer-generic reverses the vendor advantage by
/// ranking non-vendor candidates first within the same specificity.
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
    if case .pin(let p, let d) = o,
      let pinned = result.first(where: { $0.package == p && $0.driver == d })
    {
      return [pinned]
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
  /// Count one answered or unanswered ping; two consecutive misses declare
  /// the driver hung. An answer resets the streak.
  public struct Track: Equatable, Sendable {
    public private(set) var misses: Int = 0
    public init() {}
    public mutating func answered() { misses = 0 }
    /// Returns true exactly when this miss declares the driver hung.
    public mutating func missed() -> Bool {
      misses += 1
      return misses >= 2
    }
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

/// The probe/start/restart decision machine for one node. The shell feeds
/// events; the supervisor answers with the state transition (validated by
/// the registry's section 8.3 table) plus the actions to perform. Nothing
/// here knows about processes, channels or time beyond monotonic stamps.
public struct NodeSupervisor: Equatable, Sendable {
    public private(set) var state: NodeState = .discovered
  /// Candidates in ranked order with overrides already applied.
  public private(set) var candidates: [MatchCandidate]
  /// Index of the candidate currently probing or running.
  public private(set) var current: Int = 0
  public private(set) var budget = RestartBudget()
  /// The ordinal of the restart in flight or completed for the current
  /// candidate, for RestartInfo.count (section 8.2).
  public private(set) var restartOrdinal: UInt32 = 0

  public init(candidates: [MatchCandidate]) {
    self.candidates = candidates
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
    guard state == .discovered, currentCandidate != nil else { return [] }
    guard move(.matching) else { return [] }
    let c = candidates[current]
    return [.probe(package: c.package, driver: c.driver)]
  }

  /// The probe accepted: launch and start the driver.
  public mutating func probeAccepted() -> [SupervisorAction] {
    guard state == .matching, move(.starting) else { return [] }
    return [.start(restartOrdinal: restartOrdinal)]
  }

  /// The probe declined or the probe driver failed to launch: stop it and
  /// try the next candidate; with none left the node returns to Discovered
  /// and is reported once at Notice (section 6.3).
  public mutating func probeDeclined() -> [SupervisorAction] {
    guard state == .matching || state == .starting else { return [] }
    return advanceOrUnmatch(fromProbe: true)
  }

  /// `start` failed: try the next candidate, or fail the node when none is
  /// left (section 8.3 row "Starting: start fails").
  public mutating func startFailed() -> [SupervisorAction] {
    guard state == .starting else { return [] }
    return advanceOrUnmatch(fromProbe: false)
  }

  /// `start` succeeded.
  public mutating func started() -> [SupervisorAction] {
    guard state == .starting, move(.running) else { return [] }
    return []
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
  public mutating func driverFailed(at now: UInt64) -> [SupervisorAction] {
    guard state == .running || state == .suspended || state == .restarting else { return [] }
    if state != .restarting {
      guard move(.restarting) else { return [] }
    }
    switch budget.recordFailure(at: now) {
    case .restart(let delay):
      restartOrdinal &+= 1
      return [.killDriver, .scheduleRestart(afterMilliseconds: delay)]
    case .exhausted:
      guard move(.failed) else { return [] }
      // The next matching driver is tried after budget exhaustion
      // (section 8.5.4); the node itself is Failed for this candidate, and
      // the shell re-enters matching with the candidate list advanced.
      return [.killDriver, .markUnavailable]
    }
  }

  /// The backoff timer fired: start the replacement instance.
  public mutating func restartDue() -> [SupervisorAction] {
    guard state == .restarting else { return [] }
    return [.start(restartOrdinal: restartOrdinal)]
  }

  /// The replacement instance started successfully (section 8.3 row
  /// "Restarting: new instance started").
  public mutating func restartSucceeded() -> [SupervisorAction] {
    guard state == .restarting, move(.running) else { return [] }
    return []
  }

  /// After budget exhaustion the shell advances to the next candidate: the
  /// node re-enters matching when one remains, because section 8.5.4
  /// requires trying the next driver even though the table does not list
  /// the edge (DV-010).
  public mutating func tryNextCandidateAfterFailure() -> [SupervisorAction] {
    guard state == .failed, current + 1 < candidates.count else { return [] }
    current += 1
    budget.reset()
    restartOrdinal = 0
    guard move(.matching) else { return [] }
    let c = candidates[current]
    return [.probe(package: c.package, driver: c.driver)]
  }

  /// Device removal in any state ends supervision (section 8.3 row "Any").
  public mutating func removed() -> [SupervisorAction] {
    guard move(.removed) else { return [] }
    return [.stopDriver]
  }
}
