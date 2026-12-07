import TarwinTime

/// What the CPU owning a timer lane must do after a mutation serialized by
/// another CPU. The publisher uses this evidence to decide whether it must
/// send the owning CPU the port's timer kick/inter-processor interrupt.
public enum DeepRemoteComparatorAction: Equatable, Sendable {
  /// The program the owner already has is early enough, or no concrete
  /// deadline exists. Uncertainty is carried separately by
  /// `DeepRemoteComparatorNeed.uncertain`.
  case none
  /// No comparator program exists and a concrete future deadline does.
  case program(counter: UInt64)
  /// The existing program is later than the newly earliest concrete window.
  /// An existing earlier or equal program is already adequate: it wakes the
  /// owner, which drains or replans then.
  case reprogramEarlier(counter: UInt64, programmed: UInt64)
  /// The earliest window is already closed; the owner must drain now.
  case drainNow
  /// The earliest Boot instant cannot be represented in the counter epoch.
  /// This is fail-closed clock evidence, never permission to drop a timer.
  case conversionUnavailable(boot: UInt64)
  /// The kernel clock rejected the sample, ordinarily while suspend
  /// publication is in progress. The owner's resume/transition path is the
  /// only place that can re-establish the program.
  case clockUnreadable
}

/// The remote-publication decision for one lane. `uncertain` means at least
/// one source cannot prove its next instant. Even when no earlier concrete
/// compare exists, that state invalidates any deep-idle prediction the owner
/// may have made and therefore requires a kick after a publication that can
/// have introduced it.
public struct DeepRemoteComparatorNeed: Equatable, Sendable {
  public let action: DeepRemoteComparatorAction
  public let uncertain: Bool

  @_semantics("tarwin.context.any")
  public init(action: DeepRemoteComparatorAction, uncertain: Bool) {
    self.action = action
    self.uncertain = uncertain
  }

  /// Whether the publishing CPU must kick the lane's owner. A later existing
  /// program is deliberately not a kick: the owner will wake too early,
  /// observe no expired timer and replan, which is correct and avoids an
  /// extra inter-processor interrupt on the timer hot path.
  @_semantics("tarwin.context.any")
  public var requiresKick: Bool {
    uncertain || action != .none
  }
}

/// Compute the kick owed after a remote CPU changed a lane's center.
///
/// `counter` is the publishing CPU's current architectural counter sample.
/// This is valid across CPUs only because clocksource admission has proved
/// the one counter epoch; it is not a per-CPU offset estimate. The lane must
/// remain under the same serialization that made the mutation visible, so
/// the center root and `programmedComparator` cannot describe different
/// mutations. The helper programs nothing itself: only the owner may write
/// its architectural comparator.
@_semantics("tarwin.context.any")
public func deepRemoteComparatorNeed(
  clock: SystemClocks, lane: borrowing DeepTimerLane, counter: UInt64
) -> DeepRemoteComparatorNeed {
  let uncertain = lane.hasUnavailableDeadlineEvidence
  guard let now = clock.read(counter: counter) else {
    return DeepRemoteComparatorNeed(action: .clockUnreadable, uncertain: uncertain)
  }
  guard let next = lane.nextDeadline(at: now) else {
    return DeepRemoteComparatorNeed(action: .none, uncertain: uncertain)
  }
  if next.due {
    return DeepRemoteComparatorNeed(action: .drainNow, uncertain: uncertain)
  }
  guard let compare = clock.compareValue(forBoot: next.boot, counter: counter) else {
    return DeepRemoteComparatorNeed(
      action: .conversionUnavailable(boot: next.boot), uncertain: uncertain)
  }
  if compare <= counter {
    return DeepRemoteComparatorNeed(action: .drainNow, uncertain: uncertain)
  }
  guard let programmed = lane.programmedComparator else {
    return DeepRemoteComparatorNeed(action: .program(counter: compare), uncertain: uncertain)
  }
  if compare < programmed {
    return DeepRemoteComparatorNeed(
      action: .reprogramEarlier(counter: compare, programmed: programmed),
      uncertain: uncertain)
  }
  return DeepRemoteComparatorNeed(action: .none, uncertain: uncertain)
}

/// The result of a foreign-CPU lane-owned migration batch. Both comparator
/// needs are sampled only after exact timer movement and both lane-center
/// republications have completed. Nil means no timer moved, so neither lane's
/// comparator evidence changed in this operation.
public struct DeepTimerLaneMigrationRemote: Equatable, Sendable {
  public let batch: DeepTimerMigrationBatch
  public let sourceNeed, destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepTimerMigrationBatch,
    sourceNeed: DeepRemoteComparatorNeed?, destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.sourceNeed = sourceNeed
    self.destinationNeed = destinationNeed
  }
}

/// The outcome of one mutation plus the remote-kick evidence serialized with
/// it. `need` is nil exactly when the mutation itself was refused before lane
/// state changed; a successful mutation is always accompanied by evidence
/// sampled from that same serialized lane state.
public struct DeepTimerRemoteResult<Mutation> {
  public let mutation: Mutation
  public let need: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(mutation: Mutation, need: DeepRemoteComparatorNeed?) {
    self.mutation = mutation
    self.need = need
  }
}

extension DeepTimerLane {
  @_semantics("tarwin.context.any")
  private mutating func remoteMutation<Mutation>(
    _ mutation: Mutation, accepted: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Mutation> {
    guard accepted else { return DeepTimerRemoteResult(mutation: mutation, need: nil) }
    return DeepTimerRemoteResult(
      mutation: mutation,
      need: deepRemoteComparatorNeed(clock: clock, lane: self, counter: counter))
  }

  /// Arm a one-shot timer from a CPU other than the lane owner and produce
  /// the kick evidence in the same serialized operation. The mutation itself
  /// is exactly `arm`; the caller sends the lane owner's timer kick only when
  /// `need.requiresKick` is true. This composite closes the race in which a
  /// publisher drops its lane serialization between mutation and evidence
  /// and another mutation makes the sampled answer describe a different
  /// center state.
  @_semantics("tarwin.context.any")
  public mutating func armAndRemoteNeed(
    on domain: DeepDeadlineDomain, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<DeepTimerKey?> {
    let key = arm(
      on: domain, deadline: deadline, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    return remoteMutation(key, accepted: key != nil, clock: clock, counter: counter)
  }

  /// Arm a periodic timer from a foreign CPU with the mutation and kick
  /// evidence serialized together.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndRemoteNeed(
    on domain: DeepDeadlineDomain, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<DeepTimerKey?> {
    let key = armPeriodic(
      on: domain, first: first, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    return remoteMutation(key, accepted: key != nil, clock: clock, counter: counter)
  }

  /// Rearm a live timer from a foreign CPU with exact post-mutation kick
  /// evidence. Failure leaves the lane and returns no evidence, exactly as
  /// the local composite forms return no comparator update.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndRemoteNeed(
    _ key: DeepTimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = rearm(
      key, deadline: deadline, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Replace a live arming with a periodic phase from a foreign CPU and keep
  /// the resulting center root and comparator belief inside the same
  /// serialization as the mutation.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndRemoteNeed(
    _ key: DeepTimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = rearmPeriodic(
      key, first: first, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Cancel a live timer from a foreign CPU and produce exact post-cancel
  /// kick evidence. Removing the earliest timer ordinarily does not kick:
  /// the owner's already earlier interrupt is harmless and replans then.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndRemoteNeed(
    _ key: DeepTimerKey, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = cancel(key, clock: clock, counter: counter)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Change a timer's system-wake mark from a foreign CPU with serialized
  /// post-mutation comparator evidence. The mark does not loosen the awake
  /// window, but uncertainty introduced through the republication still
  /// correctly requires a kick.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndRemoteNeed(
    _ key: DeepTimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = setWakeSource(key, marked, clock: clock, counter: counter)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Publish another subsystem's coalesced window from a foreign CPU and
  /// produce the lane owner's kick evidence before the serialized operation
  /// ends. Wrong or dead keys fail closed without evidence.
  @_semantics("tarwin.context.any")
  public mutating func publishDeadlineSourceAndRemoteNeed(
    _ key: DeepDeadlineKey, publication: DeepDeadlinePublication,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = publishDeadlineSource(key, publication: publication)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Withdraw another subsystem's registration from a foreign CPU with the
  /// exact post-withdrawal center state determining whether the owner must
  /// be kicked. Removal cannot make a concrete deadline earlier, so this is
  /// ordinarily quiet; uncertainty and clock failure remain explicit.
  @_semantics("tarwin.context.any")
  public mutating func unregisterDeadlineSourceAndRemoteNeed(
    _ key: DeepDeadlineKey, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    let changed = unregisterDeadlineSource(key)
    return remoteMutation(changed, accepted: changed, clock: clock, counter: counter)
  }

  /// Move up to `output.count` lane-owned timers from `source` into this
  /// lane on a CPU other than either lane owner, republish both lane centers
  /// and return independent comparator evidence for both owners. The exact
  /// ownership movement is `migrateTimers`; this composite closes the
  /// ordering hole around it. Dropping the joint lane serialization before
  /// sampling either need could make that evidence describe a later mutation,
  /// while sampling only one side could omit the source's newly later or the
  /// destination's newly earlier deadline. Neither architectural comparator
  /// is written here: only a lane's owning CPU programs its hardware after
  /// receiving the kick evidence.
  ///
  /// A false `batch.refused` with nonzero `batch.remaining` is the bounded
  /// continuation case. When movement occurred before a later refusal, both
  /// needs still describe the real post-movement state. No movement means no
  /// lane center changed and both needs are nil, whether the cause is an
  /// empty source, an incompatible/full destination, identical lanes or an
  /// unreadable clock.
  // Invariant: as `migrateTimers`; the caller holds serialization joining
  // both distinct lanes and the output is writable below `output.count`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndRemoteNeed(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerLaneMigrationRemote {
    let batch = unsafe migrateTimers(
      from: &source, clock: clock, counter: counter, into: output)
    guard batch.moved != 0 else {
      return DeepTimerLaneMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepTimerLaneMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(clock: clock, lane: source, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(clock: clock, lane: self, counter: counter))
  }
}

/// The timer wake evidence an idle governor may use for this lane.
///
/// Uncertainty dominates every concrete window here. Comparator programming
/// can still use the concrete window, but idle-state selection must not use
/// it as a long-duration prediction while another source may hold an earlier
/// instant it cannot prove. A past concrete window remains its exact Boot
/// value; the governor's ordinary past-or-present rule turns it into a
/// zero-length prediction.
@_semantics("tarwin.context.any")
public func deepTimerLaneIdleWakePlan(
  lane: borrowing DeepTimerLane, at now: SystemTime
) -> TimerWakePlan {
  if lane.hasUnavailableDeadlineEvidence { return .unavailable }
  guard let next = lane.nextDeadline(at: now) else { return .none }
  return .atBoot(next.boot)
}
