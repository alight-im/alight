import TarwinTime

/// A typed projection binding for one external Monotonic or Boot
/// `OneShotTimers` queue registered in a lane's deadline center. Clock
/// refresh, mutation-and-replan, foreign-CPU mutation evidence and split
/// comparator-interrupt draining all use this one key/queue proof.
///
/// Scheduler sleep queues and other system-clock owners keep deadlines in
/// the same Monotonic or Boot clock their lane registration projects. Across
/// an awake clock correction, a counter-epoch refresh or a sleep resume that
/// registration must be republished inside the same published clock snapshot
/// and lane serialization as the lane-owned republication and the one
/// comparator repair, exactly as section 17.1 and 17.2 join at the deadline
/// center. These forms make that projection a typed part of the transition
/// rather than requiring every composition to hand-write the correct
/// `DeepClockRefreshRepublish` closure — the ordering hole TS-247 closed for
/// UTC projections exists identically for system-clock owners: a caller that
/// acknowledged a machine refresh while a pre-transition projection still
/// programmed the comparator would deliver timers at instants the corrected
/// clock never named.
///
/// The binding owns no queue storage: the queue remains the owner's object
/// and is passed to every form, which validates the queue's clock meaning
/// and nonzero construction identity against the binding before trusting its
/// deadlines. The registration key is validated against the lane's live
/// center on every operation, and its stable token must be that same queue
/// identity: key/queue agreement is positive evidence, not a comment a
/// composition can forget to maintain. A wrong-domain, wrong-identity or
/// dead key is explicit false publication evidence inside the refresh rather
/// than a silent skip, so the lane is fail-closed instead of reprogrammed
/// from stale state.
public struct DeepSystemClockRefreshBinding: Equatable, Sendable {
  /// Clock domain of both the queue and its deadline-center registration.
  public let domain: DeepDeadlineDomain
  /// The owner's live registration of this queue's projection.
  public let key: DeepDeadlineKey
  /// The nonzero construction identity of the queue whose projection `key`
  /// names. The registration token must carry the same value: equality is
  /// the package's positive key/queue agreement evidence, while the key's
  /// owner and generation remain the center's reuse protection.
  public let queueIdentity: UInt64

  @_semantics("tarwin.context.any")
  public init?(domain: DeepDeadlineDomain, key: DeepDeadlineKey, queueIdentity: UInt64) {
    guard queueIdentity != 0 else { return nil }
    self.domain = domain
    self.key = key
    self.queueIdentity = queueIdentity
  }

  private var timerDomain: TimerDomain {
    domain == .boot ? .boot : .monotonic
  }

  /// Publish the queue's current projection into a lane's center. The
  /// boolean is the exact evidence result: false when `key` is not this
  /// lane's live registration in the binding's domain, when the registration
  /// token is not the binding's queue identity, when the presented queue is
  /// not that identity, or when the queue's deadlines are not the binding's
  /// clock. A mismatched queue or identity is still published as explicit
  /// unavailable evidence — never interpreted through the wrong clock
  /// meaning or accepted as another queue's projection and never left as a
  /// stale pre-transition projection — because a registration the center
  /// already holds must fail closed rather than keep programming the
  /// comparator. Conversion failure of a matching queue is likewise carried
  /// in the value sent to the center.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publish(
    queue: borrowing OneShotTimers,
    into lane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard lane.deadlineSourceDomain(key) == domain else { return false }
    let identityMatches = queue.queueIdentity == queueIdentity
      && lane.deadlineSourceToken(key) == queueIdentity
    let clockMeaning = queue.timerDomain == timerDomain
    let publication = identityMatches
      ? deepSystemClockQueuePublication(
        queue: queue, domain: domain, clock: clock, counter: counter)
      : .unavailable
    let published = lane.publishDeadlineSource(key, publication: publication)
    return identityMatches && clockMeaning && published
  }

  /// Refresh the lane and this queue's projection after a clock publication
  /// has already become process-visible. The refresh uses the time page
  /// owner's kernel snapshot, republishes the system-clock projection before
  /// the one comparator repair and reports false publication evidence when
  /// the registration is not this lane's live source in the binding's domain.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func refreshLaneAfterClockPublication<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware
  ) -> DeepLaneClockRefresh? {
    deepRefreshLaneAfterClockPublication(
      clock: clock, lane: &lane, hardware: &hardware,
      republishExternal: { lane, clocks, counter in
        publish(queue: queue, into: &lane, clock: clocks, counter: counter)
      })
  }

  /// Interrupt-safe form of `refreshLaneAfterClockPublication`. The exact
  /// architecture mask token covers the snapshot read, system-clock
  /// republication and comparator program and is restored once on every
  /// outcome.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func refreshLaneAfterClockPublicationInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepLaneClockRefresh? {
    let ticket = mask()
    defer { restore(ticket) }
    return refreshLaneAfterClockPublication(
      queue: queue, clock: clock, into: &lane, hardware: &hardware)
  }

  /// Serve one target CPU's outstanding machine clock-refresh request with
  /// this queue's projection included inside the same lane serialization.
  /// The projection is republished before the single comparator repair, and
  /// the exact ticket is acknowledged only afterward: a machine correction is
  /// never completion evidence on a CPU whose system-clock timers are still
  /// programmed for the pre-transition epoch.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockRefresh<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous
  ) -> DeepClockRefreshOutcome {
    guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
    guard let refresh = refreshLaneAfterClockPublication(
      queue: queue, clock: clock, into: &lane, hardware: &hardware)
    else { return .snapshotUnavailable(ticket: ticket) }
    guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
    else { return .superseded(ticket: ticket, refresh: refresh) }
    return .acknowledged(ticket: ticket, refresh: refresh)
  }

  /// Interrupt-safe target-CPU clock-refresh service with this system-clock
  /// projection included inside the same masked critical section.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockRefreshOutcome {
    let ticket = mask()
    defer { restore(ticket) }
    return serveClockRefresh(
      queue: queue, on: cpu, clock: clock, into: &lane, hardware: &hardware,
      rendezvous: rendezvous)
  }

  /// Serve one target CPU's sleep-resume refresh with this queue's
  /// projection included. The pre-sleep comparator-program belief is
  /// discarded before the resumed snapshot is read, even when the ticket is
  /// later superseded: the counter epoch the program belonged to does not
  /// survive the sleep transition.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockResumeRefresh<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous
  ) -> DeepClockRefreshOutcome {
    guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
    lane.noteComparatorHardwareLost()
    guard let refresh = refreshLaneAfterClockPublication(
      queue: queue, clock: clock, into: &lane, hardware: &hardware)
    else { return .snapshotUnavailable(ticket: ticket) }
    guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
    else { return .superseded(ticket: ticket, refresh: refresh) }
    return .acknowledged(ticket: ticket, refresh: refresh)
  }

  /// Interrupt-safe target-CPU sleep-resume service with this system-clock
  /// projection included inside the same masked critical section.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockResumeRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: borrowing OneShotTimers,
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockRefreshOutcome {
    let ticket = mask()
    defer { restore(ticket) }
    return serveClockResumeRefresh(
      queue: queue, on: cpu, clock: clock, into: &lane, hardware: &hardware,
      rendezvous: rendezvous)
  }
}
