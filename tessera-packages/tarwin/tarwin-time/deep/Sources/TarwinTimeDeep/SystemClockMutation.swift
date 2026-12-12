import TarwinTime

// Typed mutation ownership for an external Monotonic or Boot `OneShotTimers`
// queue registered in a deep lane. The registration binding already carries
// positive key/queue identity evidence for clock refresh; these forms use the
// same evidence before queue mutation so an arm, rearm, cancellation, wake
// mark or drain cannot become detached from the center projection and the one
// architectural comparator program that represents it.
extension DeepSystemClockRefreshBinding {
  /// Whether `queue` and `key` positively name the same projection source in
  /// `lane`. Mutation forms require all four facts before touching the queue:
  /// the lane registration is live in the binding's clock domain, its token is
  /// the binding identity, the presented queue has that same nonzero
  /// construction identity, and the queue's deadlines are the same clock the
  /// registration projects. Center owner/generation validation remains inside
  /// the lane queries; token equality is key/queue agreement evidence.
  @_semantics("tarwin.context.any")
  private func ownsProjectionMutation(
    queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane
  ) -> Bool {
    lane.deadlineSourceDomain(key) == domain
      && lane.deadlineSourceToken(key) == queueIdentity
      && queue.queueIdentity == queueIdentity
      && queue.timerDomain == (domain == .boot ? .boot : .monotonic)
  }

  /// The queue's current center projection. This helper is used only after
  /// ownership validation, so a mismatch cannot be reinterpreted through the
  /// wrong clock. Conversion failure remains explicit unavailable evidence.
  @_semantics("tarwin.context.any")
  private func mutationPublication(
    queue: borrowing OneShotTimers, clock: SystemClocks, counter: UInt64
  ) -> DeepDeadlinePublication {
    deepSystemClockQueuePublication(queue: queue, domain: domain, clock: clock, counter: counter)
  }

  // MARK: Owning-CPU mutation-and-replan composition
  //
  // A system-clock mutation that returns before projection publication and
  // comparator repair can leave the lane programmed for a window that no
  // longer exists, or unprogrammed for one that now does. These forms make
  // mutation, projection and the owning CPU's comparator program one
  // serialized operation. The caller must serialize the queue and lane
  // together; the binding itself owns neither object. Failure before mutation
  // returns nil comparator evidence and leaves queue, center and hardware
  // state untouched.

  /// Arm a one-shot Monotonic or Boot timer, republish its exact projection
  /// and reprogram the owning CPU's comparator in one serialized operation.
  @_semantics("tarwin.context.any")
  public func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    deadline: UInt64, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter),
      let armed = queue.arm(
        deadline: deadline, at: now, tolerance: tolerance, slack: slack,
        cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Arm a periodic timer with exact phase `first + n * period`, republish
  /// and reprogram in the same serialized operation as `armAndReplan`.
  @_semantics("tarwin.context.any")
  public func armPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    first: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter),
      let armed = queue.armPeriodic(
        first: first, period: period, at: now, tolerance: tolerance, slack: slack,
        cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Change a live one-shot deadline, republish and reprogram in one
  /// serialized operation. A refused rearm leaves the prior queue,
  /// projection and comparator belief untouched.
  @_semantics("tarwin.context.any")
  public func rearmAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter),
      queue.rearm(
        timer, deadline: deadline, at: now, tolerance: tolerance, slack: slack,
        wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Replace a live arming with a periodic phase, republish and reprogram in
  /// one serialized operation.
  @_semantics("tarwin.context.any")
  public func rearmPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter),
      queue.rearmPeriodic(
        timer, first: first, period: period, at: now, tolerance: tolerance,
        slack: slack, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Cancel a live timer, republish and reprogram in one serialized
  /// operation. Removing the earliest timer must never leave the CPU
  /// programmed for a deadline that no longer exists when a later one is
  /// known.
  @_semantics("tarwin.context.any")
  public func cancelAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane), queue.cancel(timer)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Change a timer's wake-source mark, republish and reprogram in one
  /// serialized operation. The mark does not change the awake deadline
  /// ordering, but it is still queue mutation evidence: republication can
  /// expose conversion uncertainty and an owner whose comparator program was
  /// lost must be repaired before the operation returns.
  @_semantics("tarwin.context.any")
  public func setWakeSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane), queue.setWakeSource(timer, marked)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  // MARK: Foreign-CPU mutation evidence
  //
  // A mutation made while serializing the lane from another CPU must not write
  // that lane owner's architectural comparator. It still needs the same atomic
  // mutation/projection/evidence edge: dropping serialization before sampling
  // the need would let the kick describe center state replaced by another
  // mutation. These forms return evidence only for accepted mutations; the
  // caller kicks the owner only when `need.requiresKick` is true.

  @_semantics("tarwin.context.any")
  private func remoteMutationResult<Mutation>(
    queue: borrowing OneShotTimers, into lane: inout DeepTimerLane,
    mutation: Mutation, accepted: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Mutation> {
    guard accepted else { return DeepTimerRemoteResult(mutation: mutation, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: mutationPublication(queue: queue, clock: clock, counter: counter),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: mutation, need: published.need)
  }

  /// Arm a one-shot timer from a CPU other than the lane owner and produce
  /// exact post-mutation comparator-kick evidence.
  @_semantics("tarwin.context.any")
  public func armAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let armed = queue.arm(
      deadline: deadline, at: now, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: armed, accepted: armed != nil,
      clock: clock, counter: counter)
  }

  /// Arm a periodic timer from a foreign CPU with projection and owner-kick
  /// evidence serialized with the mutation.
  @_semantics("tarwin.context.any")
  public func armPeriodicAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    first: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let armed = queue.armPeriodic(
      first: first, period: period, at: now, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: armed, accepted: armed != nil,
      clock: clock, counter: counter)
  }

  /// Rearm a one-shot timer from a foreign CPU. Refusal leaves the old timer
  /// and projection untouched and carries no evidence.
  @_semantics("tarwin.context.any")
  public func rearmAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let changed = queue.rearm(
      timer, deadline: deadline, at: now, tolerance: tolerance, slack: slack,
      wakeSource: wakeSource)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Replace a live arming with a periodic phase from a foreign CPU and keep
  /// the projection and comparator evidence inside the same serialized
  /// mutation.
  @_semantics("tarwin.context.any")
  public func rearmPeriodicAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane),
      let now = clock.read(counter: counter)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let changed = queue.rearmPeriodic(
      timer, first: first, period: period, at: now, tolerance: tolerance,
      slack: slack, wakeSource: wakeSource)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Cancel a timer from a foreign CPU and produce exact post-cancellation
  /// evidence. Removing a timer need not kick when the owner's existing
  /// program is already earlier; that spare wake replans then.
  @_semantics("tarwin.context.any")
  public func cancelAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let changed = queue.cancel(timer)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Change a timer's wake-source mark from a foreign CPU. The mark is sleep
  /// policy rather than an awake comparator window, but publication and
  /// evidence remain atomic so conversion uncertainty or an unprogrammed
  /// owner is never hidden.
  @_semantics("tarwin.context.any")
  public func setWakeSourceAndRemoteNeed(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionMutation(queue: queue, in: lane)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let changed = queue.setWakeSource(timer, marked)
    return remoteMutationResult(
      queue: queue, into: &lane, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  // MARK: Split comparator-interrupt draining

  /// Drain due expirations in deadline order, bounded exactly by caller
  /// storage, and republish the post-drain projection when at least one timer
  /// was drained. This is the system-clock owner half of a split comparator
  /// interrupt: the lane identifies this registration as the pre-drain root,
  /// this operation drains and republishes, and the lane finish pass makes
  /// the single comparator program from all post-drain evidence. Nil means
  /// the queue and registration do not positively agree; nothing drains
  /// because the composition could not represent the batch to the comparator.
  // Invariant: writes only below `output.count`; the caller vouches that the
  // whole output buffer is writable and serializes queue and lane together.
  @_semantics("tarwin.context.any")
  @unsafe public func takeExpirationBatchAndPublish(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard ownsProjectionMutation(queue: queue, in: lane) else { return nil }
    let drained: Int
    if let now = clock.read(counter: counter) {
      drained = unsafe queue.takeExpirationBatch(at: now, into: output)
    } else {
      drained = 0
    }
    if drained != 0 {
      _ = lane.publishDeadlineSource(
        key, publication: mutationPublication(queue: queue, clock: clock, counter: counter))
    }
    return drained
  }

  // MARK: System-sleep evidence
  //
  // System sleep uses owner-authenticated wake marks, never the deadline
  // center's awake projection: the projection deliberately does not say which
  // timer is a wake source. The same key/queue proof that protects mutation
  // therefore also protects the sleep fold. A mismatch is fail-closed
  // unavailable wake evidence in the fold, so a caller that nevertheless
  // continues admission reaches `wakeUnavailable` rather than silently
  // dropping a wake obligation.

  /// This queue's exact sleep admission when it is the bound projection
  /// owner. Nil is ownership mismatch rather than admissible evidence.
  @_semantics("tarwin.context.any")
  public func systemSleepAdmission(
    queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane
  ) -> TimerSleepAdmission? {
    guard ownsProjectionMutation(queue: queue, in: lane) else { return nil }
    return queue.systemSleepAdmission
  }

  /// The bound queue's earliest wake-source obligation while preparing for
  /// system sleep. Nil is ownership mismatch; `.none` is positive evidence
  /// that the exact queue has no wake-source obligation.
  @_semantics("tarwin.context.any")
  public func nextWakeForSystemSleep(
    queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane,
    clock: SystemClocks, counter: UInt64
  ) -> TimerWakePlan? {
    guard ownsProjectionMutation(queue: queue, in: lane) else { return nil }
    return queue.nextWake(clock: clock, counter: counter, preparingSleep: true)
  }

  /// Fold this queue's wake and admission evidence into the machine's system
  /// sleep obligations. The read is heap-root evidence, never a scan of timer
  /// storage. False means the queue, registration token, lane registration or
  /// clock meaning did not positively agree; the fold then carries
  /// `.unavailable` wake evidence so ownership damage cannot be mistaken for
  /// an absence of wake timers.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func includeSleepTimers(
    queue: borrowing OneShotTimers, in lane: borrowing DeepTimerLane,
    into folded: inout SystemSleepTimers, clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard ownsProjectionMutation(queue: queue, in: lane) else {
      folded.include(wakePlan: .unavailable, admission: .admissible)
      return false
    }
    folded.include(queue, clock: clock, counter: counter)
    return true
  }

  // MARK: Interrupt-safe forms
  //
  // Masking interrupts is the complete same-CPU exclusion for a per-CPU lane
  // and the external queue serialized with it. Every form masks before the
  // mutation and restores the exact caller token after publication and the
  // comparator program, including when mutation is refused. Remote-CPU
  // mutation remains governed by the `AndRemoteNeed` evidence because one
  // CPU's mask never excludes another CPU.

  /// Interrupt-safe form of `armAndReplan`.
  @_semantics("tarwin.context.any")
  public func armAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    deadline: UInt64, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armAndReplan(
      queue: &queue, into: &lane, deadline: deadline, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `armPeriodicAndReplan`.
  @_semantics("tarwin.context.any")
  public func armPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    first: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armPeriodicAndReplan(
      queue: &queue, into: &lane, first: first, period: period, clock: clock,
      counter: counter, hardware: &hardware, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmAndReplan`.
  @_semantics("tarwin.context.any")
  public func rearmAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmAndReplan(
      queue: &queue, into: &lane, timer, deadline: deadline, clock: clock,
      counter: counter, hardware: &hardware, tolerance: tolerance, slack: slack,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmPeriodicAndReplan`.
  @_semantics("tarwin.context.any")
  public func rearmPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmPeriodicAndReplan(
      queue: &queue, into: &lane, timer, first: first, period: period,
      clock: clock, counter: counter, hardware: &hardware, tolerance: tolerance,
      slack: slack, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `cancelAndReplan`.
  @_semantics("tarwin.context.any")
  public func cancelAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return cancelAndReplan(
      queue: &queue, into: &lane, timer, clock: clock, counter: counter,
      hardware: &hardware)
  }

  /// Interrupt-safe form of `setWakeSourceAndReplan`. The mask covers the
  /// queue mark, projection publication and comparator repair even though the
  /// mark itself does not alter awake deadline ordering.
  @_semantics("tarwin.context.any")
  public func setWakeSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    queue: inout OneShotTimers, into lane: inout DeepTimerLane,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return setWakeSourceAndReplan(
      queue: &queue, into: &lane, timer, marked, clock: clock, counter: counter,
      hardware: &hardware)
  }
}
