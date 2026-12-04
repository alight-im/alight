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
