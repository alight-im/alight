// Driver updates (DeviceKit.md section 8.8). Pure decision logic: the
// manager shell owns installation notices, outstanding-request accounting,
// process replacement and the kernel restart path.

/// Stop reasons of the Driver protocol (section 8.2).
public enum StopReason: String, Equatable, Sendable {
  case unbind = "Unbind"
  case removed = "Removed"
  case update = "Update"
  case shutdown = "Shutdown"
  case restartRequested = "RestartRequested"
}

/// One newly installed driver version awaiting its node's idle point.
public struct DriverUpdateOffer: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let version: String
  public let packageDigest: UInt64
  public let driverAPI: DriverAPIVersion

  public init(
    package: String, driver: String, version: String, packageDigest: UInt64,
    driverAPI: DriverAPIVersion
  ) {
    self.package = package
    self.driver = driver
    self.version = version
    self.packageDigest = packageDigest
    self.driverAPI = driverAPI
  }
}

/// The manager shell starts the ordinary restart path with `StopReason.update`.
/// `zeroRestartState` is exactly the section 8.5.2 rule: the region is zeroed
/// when the driver's version changes.
public struct DriverUpdateInstruction: Equatable, Sendable {
  public let offer: DriverUpdateOffer
  public let stopReason: StopReason
  public let zeroRestartState: Bool

  public init(offer: DriverUpdateOffer, zeroRestartState: Bool) {
    self.offer = offer
    self.stopReason = .update
    self.zeroRestartState = zeroRestartState
  }
}

/// Tracks the section 8.8 idle point: no outstanding requests for a
/// continuous 100 ms. The shell reports installation, every transition of the
// node's outstanding-request count, the idle timer it scheduled, and the end
/// of a replacement it started. Several updates installed before replacement
/// collapse to the latest installed offer (DV-014).
public struct DriverUpdateCoordinator: Equatable, Sendable {
  public static let idleMilliseconds: UInt64 = 100

  private var pending: DriverUpdateOffer?
  private var pendingZeroRestartState = false
  private var idleSince: UInt64?
  private var replacing = false

  public init() {}

  /// Whether an update is waiting for the idle point. This is diagnostic
  /// state for `devicekit status`; it is not authority to start replacement.
  public var waitingForIdle: Bool { pending != nil && !replacing }

  /// The monotonic millisecond deadline of the current continuous idle
  /// interval, or nil when no update is waiting for one. The shell arms its
  /// own timer at this exact instant; firing early is harmless because the
  /// continuous interval is re-evaluated rather than assumed complete.
  public var idleDeadline: UInt64? {
    guard pending != nil, !replacing, let idleSince else { return nil }
    return idleSince &+ Self.idleMilliseconds
  }

  /// Record a newly installed update. `currentVersion` is the version of the
  /// driver instance currently bound to the node. A later installation
  /// supersedes an older still-pending offer; it never stacks two updates.
  @discardableResult
  public mutating func install(
    _ offer: DriverUpdateOffer, currentVersion: String,
    outstandingRequests: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    pending = offer
    pendingZeroRestartState = offer.version != currentVersion
    if !replacing {
      if outstandingRequests == 0 {
        if idleSince == nil { idleSince = now }
      } else {
        idleSince = nil
      }
    }
    return evaluate(at: now)
  }

  /// Report the node's outstanding-request count. The shell must report every
  /// zero/nonzero transition; repeated zero reports do not restart the
  /// continuous idle interval.
  @discardableResult
  public mutating func outstandingRequests(
    _ count: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    guard !replacing else { return nil }
    if count == 0 {
      if idleSince == nil { idleSince = now }
    } else {
      idleSince = nil
    }
    return evaluate(at: now)
  }

  /// Fire the timer the shell scheduled for the current idle deadline.
  /// Replaying or delaying a timer is harmless: only the continuous timestamp
  /// arithmetic decides whether the point has arrived.
  @discardableResult
  public mutating func idleTimer(at now: UInt64) -> DriverUpdateInstruction? {
    evaluate(at: now)
  }

  /// The replacement started by a prior instruction has finished (successfully
  /// or through the restart failure path). If a newer update was installed in
  /// the meantime, its own continuous idle interval starts now; time spent
  /// inside the earlier replacement is not idle time available to it.
  @discardableResult
  public mutating func replacementFinished(
    outstandingRequests: UInt64, at now: UInt64
  ) -> DriverUpdateInstruction? {
    guard replacing else { return nil }
    replacing = false
    idleSince = pending != nil && outstandingRequests == 0 ? now : nil
    return evaluate(at: now)
  }

  private mutating func evaluate(at now: UInt64) -> DriverUpdateInstruction? {
    guard !replacing, let offer = pending, let since = idleSince,
      now &- since >= Self.idleMilliseconds
    else { return nil }
    pending = nil
    idleSince = nil
    replacing = true
    return DriverUpdateInstruction(offer: offer, zeroRestartState: pendingZeroRestartState)
  }
}

/// One update replacement the manager shell must start. `generation` is the
/// exact completion token the shell returns to `replacementFinished`; it is
/// nonzero, monotonically increasing across the center and never reused across
/// nodes or node lifetimes, so a late completion of a superseded or removed
/// replacement cannot be consumed as the end of another update.
public struct DeviceKitDriverUpdateStart: Equatable, Sendable {
  public let node: UInt64
  public let generation: UInt64
  public let instruction: DriverUpdateInstruction

  public init(node: UInt64, generation: UInt64, instruction: DriverUpdateInstruction) {
    self.node = node
    self.generation = generation
    self.instruction = instruction
  }
}

/// The exact idle-point timer the shell arms for one node. A newer timer for
/// the same node retires every older generation without a separate cancel
/// message, exactly as the manager runtime's restart timers do.
public struct DeviceKitDriverUpdateTimer: Equatable, Sendable {
  public let node: UInt64
  public let generation: UInt64
  public let dueAt: UInt64

  public init(node: UInt64, generation: UInt64, dueAt: UInt64) {
    self.node = node
    self.generation = generation
    self.dueAt = dueAt
  }
}

/// The ordered effects of one driver-update event. Starts are replacement
/// instructions; timers are shell-owned idle timers. Both use the same
/// nonzero center-wide generation space so every asynchronous answer is exact.
public struct DeviceKitDriverUpdateDecision: Equatable, Sendable {
  public var starts: [DeviceKitDriverUpdateStart] = []
  public var timers: [DeviceKitDriverUpdateTimer] = []

  public init() {}

  public static let empty = DeviceKitDriverUpdateDecision()

  public var isEmpty: Bool { starts.isEmpty && timers.isEmpty }
}

/// The manager's indexed driver-update ownership across every live node
/// (DeviceKit.md section 8.8). `DriverUpdateCoordinator` decides one node's
/// continuous idle interval; this center owns the asynchronous edges the
/// coordinator deliberately leaves to the shell: which nodes exist, exact
/// idle-timer generations, exact replacement-completion generations and
/// removal of all update state before hot-unplug's first driver call.
///
/// The shell composes this value under the same serialization as
/// `DeviceKitManagerRuntime`. When a start is emitted the shell performs the
/// ordinary driver replacement path with `StopReason.update`, including the
/// instruction's restart-state zeroing decision, and reports its completion
/// exactly once with the start's generation. Success and failure both end
/// that replacement; failure ownership inside the replacement remains the
/// ordinary restart path's, while this center only owns whether a newer
/// installed offer may begin counting idle time.
public struct DeviceKitDriverUpdateCenter: Sendable {
  private struct Row: Sendable {
    var coordinator = DriverUpdateCoordinator()
    var timer: (generation: UInt64, dueAt: UInt64)?
    var replacementInFlight: UInt64?
  }

  /// One row per live node. Rows are explicit because installation reports
  /// for unknown or already removed nodes must be inert rather than creating
  /// update state for hardware the manager does not supervise.
  private var rows: [UInt64: Row] = [:]
  /// Center-wide generation source. Tokens are never reused across nodes or
  /// node lifetimes, so a late answer cannot become valid merely because a
  /// boot-local node identifier is later admitted again.
  private var nextGeneration: UInt64 = 0

  public init() {}

  /// The number of live nodes whose update state this center owns.
  public var supervisedNodeCount: Int { rows.count }

  /// Register one newly discovered live node. Repeated discovery of the same
  /// live node is a shell bookkeeping error and is inert; removal followed by
  /// a genuinely new node lifetime registers a fresh row whose later tokens
  /// still come from the center-wide never-reused generation source.
  public mutating func nodeDiscovered(_ node: UInt64) {
    guard rows[node] == nil else { return }
    rows[node] = Row()
  }

  /// The exact live idle timer for a node, if one is armed.
  public func pendingTimer(for node: UInt64) -> (generation: UInt64, dueAt: UInt64)? {
    rows[node]?.timer
  }

  /// The exact replacement generation currently awaiting completion, if any.
  public func replacementInFlight(for node: UInt64) -> UInt64? {
    rows[node]?.replacementInFlight
  }

  /// Whether this live node has an installed update waiting for its idle
  /// point. Unknown nodes have no pending update.
  public func waitingForIdle(node: UInt64) -> Bool {
    rows[node]?.coordinator.waitingForIdle ?? false
  }

  private mutating func mintGeneration() -> UInt64 {
    nextGeneration &+= 1
    // Zero is never live. Generation consumption cannot practically wrap,
    // but exact ownership does not rely on that practicality argument.
    if nextGeneration == 0 { nextGeneration = 1 }
    return nextGeneration
  }

  /// Consume the one-node coordinator's answer and publish either a start or
  /// the current exact idle timer. Re-arming the same deadline is elided
  /// while it remains live; changing the deadline retires the older token by
  /// replacement rather than depending on a cancellation transport.
  private mutating func publish(
    node: UInt64, row: inout Row, instruction: DriverUpdateInstruction?,
    into decision: inout DeviceKitDriverUpdateDecision
  ) {
    if let instruction {
      row.timer = nil
      let generation = mintGeneration()
      row.replacementInFlight = generation
      decision.starts.append(
        DeviceKitDriverUpdateStart(node: node, generation: generation, instruction: instruction))
      return
    }

    guard let deadline = row.coordinator.idleDeadline else {
      row.timer = nil
      return
    }
    if row.timer?.dueAt == deadline { return }
    let generation = mintGeneration()
    row.timer = (generation: generation, dueAt: deadline)
    decision.timers.append(
      DeviceKitDriverUpdateTimer(node: node, generation: generation, dueAt: deadline))
  }

  /// Record an update installation for one live node. `currentVersion` is the
  /// version of the instance currently bound when the installation report is
  /// serialized. Reports for unknown or removed nodes are inert: they must
  /// not allocate update rows or resurrect a device whose replacement is
  /// already owned by removal.
  public mutating func install(
    node: UInt64, offer: DriverUpdateOffer, currentVersion: String,
    outstandingRequests: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    guard var row = rows[node] else { return .empty }
    var decision = DeviceKitDriverUpdateDecision()
    let instruction = row.coordinator.install(
      offer, currentVersion: currentVersion,
      outstandingRequests: outstandingRequests, at: now)
    publish(node: node, row: &row, instruction: instruction, into: &decision)
    rows[node] = row
    return decision
  }

  /// Report the exact outstanding-request count of one live node. Reports
  /// for nodes the center does not supervise are inert. During a replacement
  /// the one-node coordinator deliberately does not count time toward a
  /// newer offer; the completion report supplies the exact count at the end
  /// of that replacement.
  public mutating func outstandingRequests(
    node: UInt64, count: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    guard var row = rows[node] else { return .empty }
    var decision = DeviceKitDriverUpdateDecision()
    let instruction = row.coordinator.outstandingRequests(count, at: now)
    publish(node: node, row: &row, instruction: instruction, into: &decision)
    rows[node] = row
    return decision
  }

  /// Fire an idle timer. Only the exact live generation of the exact node is
  /// evaluated. A consumed early fire is rearmed for the same deadline under
  /// a fresh generation; stale, foreign, zero or already consumed generations
  /// are inert before they can start a replacement outside the continuous
  /// section 8.8 idle point.
  public mutating func idleTimerFired(
    node: UInt64, generation: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    guard var row = rows[node], row.timer?.generation == generation else { return .empty }
    row.timer = nil
    var decision = DeviceKitDriverUpdateDecision()
    let instruction = row.coordinator.idleTimer(at: now)
    publish(node: node, row: &row, instruction: instruction, into: &decision)
    rows[node] = row
    return decision
  }

  /// Report that the replacement started by `generation` has finished, either
  /// successfully or through the ordinary restart failure path. Only the
  /// exact in-flight generation completes it. Completion of a replacement is
  /// not itself success evidence and does not complete a newer update: if an
  /// offer was installed during the replacement, its continuous idle interval
  /// starts at this completion with the exact outstanding count reported here.
  public mutating func replacementFinished(
    node: UInt64, generation: UInt64, outstandingRequests: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    guard var row = rows[node], row.replacementInFlight == generation else { return .empty }
    row.replacementInFlight = nil
    var decision = DeviceKitDriverUpdateDecision()
    let instruction = row.coordinator.replacementFinished(
      outstandingRequests: outstandingRequests, at: now)
    publish(node: node, row: &row, instruction: instruction, into: &decision)
    rows[node] = row
    return decision
  }

  /// Commit update-state removal before hot-unplug's first asynchronous
  /// prepare or stop call. Section 8.7 removal has no cancel edge, so pending
  /// offers, live idle timers and replacement-completion ownership all end
  /// here rather than after the script: a late timer or completion must never
  /// start or account replacement work for hardware that is leaving.
  public mutating func nodeRemovalBegan(_ node: UInt64) {
    rows[node] = nil
  }

  /// Forget terminal update state after the removal transition. State was
  /// already retired at removal commitment; this form is idempotent for
  /// shells whose removal barrier naturally reports the final transition.
  public mutating func nodeRemoved(_ node: UInt64) {
    rows[node] = nil
  }
}

/// Shell capabilities invoked by driver-update decisions. Both are invocation
/// boundaries only: starting a replacement is not completion evidence, and an
/// armed timer becomes evidence only when its exact generation is reported
/// back to the center.
public protocol DeviceKitDriverUpdateShellCapabilities: Sendable {
  /// Begin the ordinary driver replacement path for this exact update start,
  /// using `StopReason.update` and the instruction's restart-state zeroing
  /// decision. The shell reports the end of that path exactly once with the
  /// start generation.
  func startDriverUpdate(_ start: DeviceKitDriverUpdateStart)
  /// Arm the shell timer source for this exact idle-point generation. A newer
  /// timer for the same node retires older generations by token replacement;
  /// no separate cancellation message is required.
  func armDriverUpdateTimer(_ timer: DeviceKitDriverUpdateTimer)
}

/// Canonical invocation adapter for `DeviceKitDriverUpdateCenter` decisions.
/// The center remains a pure serialized owner of idle time, generations and
/// node lifetimes; this adapter performs the shell effects of one event
/// exactly once before returning its decision as bookkeeping evidence. The
/// caller must not execute the returned arrays a second time.
///
/// The executor is stateless and not itself a serialization boundary. Keep it
/// under the same manager serialization as the update center, process
/// replacement machinery and timer source.
public struct DeviceKitDriverUpdateShellExecutor<C: DeviceKitDriverUpdateShellCapabilities> {
  public let capabilities: C

  public init(capabilities: C) {
    self.capabilities = capabilities
  }

  /// Invoke every effect of one already produced decision in deterministic
  /// order. Present center events produce either a start or a timer, never a
  /// causal pair; the fixed order merely prevents shell-dependent dispatch.
  public func execute(_ decision: DeviceKitDriverUpdateDecision) {
    for start in decision.starts { capabilities.startDriverUpdate(start) }
    for timer in decision.timers { capabilities.armDriverUpdateTimer(timer) }
  }

  /// Record an update installation and invoke whatever exact effect it
  /// produces before returning the decision evidence.
  @discardableResult
  public func install(
    center: inout DeviceKitDriverUpdateCenter,
    node: UInt64, offer: DriverUpdateOffer, currentVersion: String,
    outstandingRequests: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    let decision = center.install(
      node: node, offer: offer, currentVersion: currentVersion,
      outstandingRequests: outstandingRequests, at: now)
    execute(decision)
    return decision
  }

  /// Report the exact outstanding-request count and invoke the resulting
  /// timer or replacement start exactly once.
  @discardableResult
  public func outstandingRequests(
    center: inout DeviceKitDriverUpdateCenter,
    node: UInt64, count: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    let decision = center.outstandingRequests(node: node, count: count, at: now)
    execute(decision)
    return decision
  }

  /// Fire one exact idle-timer generation and invoke the resulting effect
  /// exactly once. Stale generations produce no invocation.
  @discardableResult
  public func idleTimerFired(
    center: inout DeviceKitDriverUpdateCenter,
    node: UInt64, generation: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    let decision = center.idleTimerFired(node: node, generation: generation, at: now)
    execute(decision)
    return decision
  }

  /// Complete one exact replacement generation and invoke any newer offer's
  /// next idle timer exactly once.
  @discardableResult
  public func replacementFinished(
    center: inout DeviceKitDriverUpdateCenter,
    node: UInt64, generation: UInt64, outstandingRequests: UInt64, at now: UInt64
  ) -> DeviceKitDriverUpdateDecision {
    let decision = center.replacementFinished(
      node: node, generation: generation, outstandingRequests: outstandingRequests, at: now)
    execute(decision)
    return decision
  }
}
