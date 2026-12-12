import TarwinTime

/// One UTC timer whose ownership moved between two deep queues. The source
/// key is dead once the entry is produced; the timer object owner replaces it
/// with `destination` under its own serialization. `cookie` lets a fixed-
/// capacity owner match the record it already holds without scanning queue
/// storage.
public struct DeepUTCTimerMigrationEntry: Equatable, Sendable {
  public let cookie: UInt64
  public let source, destination: TimerKey

  @_semantics("tarwin.context.any")
  public init(cookie: UInt64, source: TimerKey, destination: TimerKey) {
    self.cookie = cookie
    self.source = source
    self.destination = destination
  }
}

/// The outcome of one bounded UTC migration batch. `remaining` is the number
/// of timers still owned by the source. `refused` means migration could not
/// proceed because a lane registration was wrong or the destination queue was
/// incompatible or full, never merely that the caller supplied a smaller
/// batch buffer. A false `refused` with nonzero `remaining` is the bounded-
/// batch continuation case.
public struct DeepUTCTimerMigrationBatch: Equatable, Sendable {
  public let moved, remaining: Int
  public let refused: Bool

  @_semantics("tarwin.context.any")
  public init(moved: Int, remaining: Int, refused: Bool) {
    self.moved = moved
    self.remaining = remaining
    self.refused = refused
  }

  @_semantics("tarwin.context.any")
  public var complete: Bool { remaining == 0 && !refused }
}

/// The result of a foreign-CPU UTC migration batch. Both comparator needs
/// are sampled only after the exact queue migration and both center
/// publications have completed. Nil means no timer moved, so neither lane's
/// comparator evidence changed in this operation.
public struct DeepUTCTimerMigrationRemote: Equatable, Sendable {
  public let batch: DeepUTCTimerMigrationBatch
  public let sourceNeed, destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepUTCTimerMigrationBatch,
    sourceNeed: DeepRemoteComparatorNeed?, destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.sourceNeed = sourceNeed
    self.destinationNeed = destinationNeed
  }
}

/// The result of a source-owner UTC migration batch. The source comparator
/// update is serialized with exact wall-clock ownership transfer, while
/// `destinationNeed` is the kick evidence owed to the foreign destination
/// owner. Nil destination evidence means no timer moved, so the destination
/// center did not change in this operation.
public struct DeepUTCTimerMigrationSourceReplan {
  public let batch: DeepUTCTimerMigrationBatch
  public let comparator: DeepTicklessUpdate
  public let destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepUTCTimerMigrationBatch, comparator: DeepTicklessUpdate,
    destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.comparator = comparator
    self.destinationNeed = destinationNeed
  }
}

/// A fixed-storage queue of kernel timers whose deadlines are absolute UTC
/// nanoseconds. This wrapper is the deep composition boundary around
/// `OneShotTimers`: it fixes the clock domain to UTC and adds the projection
/// a deadline center needs. Timer owners keep deadlines in UTC here; only
/// the currently projected Boot window is published for comparator
/// coalescing, so a UTC step, slew or leap smear never rewrites timer
/// objects.
///
/// Serialize all mutation, draining, publication and clock transitions under
/// the same per-CPU lane lock as the center registration this queue feeds.
@safe
public struct DeepUTCTimerQueue: ~Copyable {
  private var timers: OneShotTimers

  /// Construct over pinned exclusive backing. `identity` is nonzero and is
  /// fresh whenever the backing is reinitialized. `wakesSystem` is the
  /// queue's wake-source capability; individual timers still carry explicit
  /// wake marks exactly as section 17.2 rule 2 requires.
  // Invariant: stores caller backing only after `OneShotTimers` validates
  // it. The caller of this `@unsafe` initializer vouches that the backing is
  // pinned and exclusively held for the queue's whole lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, wakesSystem: Bool
  ) {
    guard let timers = unsafe OneShotTimers(
      storage: storage, identity: identity, domain: .utc, wakesSystem: wakesSystem)
    else { return nil }
    self.timers = consume timers
  }

  @_semantics("tarwin.context.any")
  public var count: Int { timers.count }

  /// The nonzero queue identity fixed at construction. Migration and
  /// CPU-offline compositions use it as positive ownership evidence when a
  /// registration claims to name this exact queue rather than merely a Boot
  /// source with the same projection meaning.
  @_semantics("tarwin.context.any")
  public var queueIdentity: UInt64 { timers.queueIdentity }

  /// Whether `key` is positive evidence that this lane registration names
  /// this exact queue: live Boot-domain projection meaning plus the queue's
  /// nonzero construction identity as the registration token. The center
  /// key's owner/generation remains reuse protection; token equality is the
  /// key/queue agreement evidence.
  @_semantics("tarwin.context.any")
  private func ownsProjectionRegistration(
    _ key: DeepDeadlineKey, in lane: borrowing DeepTimerLane
  ) -> Bool {
    lane.deadlineSourceDomain(key) == .boot
      && lane.deadlineSourceToken(key) == queueIdentity
  }

  /// Visit each live UTC timer cookie exactly once in heap order. The audit
  /// touches only the active heap prefix, never empty pinned backing capacity;
  /// heap order is evidence layout, not a firing-order guarantee.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    timers.forEachActiveCookie(body)
  }

  /// Whether this queue can accept the complete live occupancy of `source`
  /// for CPU offline before any destructive export begins. The underlying
  /// queue evidence includes clock meaning, free slots, generation space and
  /// wake capability. Lane registration evidence is separate because it is
  /// owned by the two deadline centers, not by the UTC queues.
  @_semantics("tarwin.context.any")
  public func canAcceptAllTimersForCPUOffline(
    from source: borrowing DeepUTCTimerQueue
  ) -> Bool {
    timers.canAcceptAllTimersForCPUOffline(from: source.timers)
  }

  /// Project the earliest closing UTC window onto Boot for publication in a
  /// deadline center. The center registration for a UTC queue is always a
  /// Boot-domain source: the architectural comparator and sleep alarm both
  /// run from Boot time. Failure to sample the clock is explicit unavailable
  /// evidence; a UTC deadline is never silently withdrawn.
  @_semantics("tarwin.context.any")
  public func publication(clock: SystemClocks, counter: UInt64) -> DeepDeadlinePublication {
    guard let now = clock.read(counter: counter) else { return .unavailable }
    let plan = timers.nextWake(clock: clock, counter: counter, preparingSleep: false)
    return deepTimerLanePublication(plan, domain: .boot, at: now)
  }

  /// Publish the current projection into a lane's center. `key` must be a
  /// live Boot-domain registration whose token is this queue's nonzero
  /// construction identity: center key validation and positive key/queue
  /// agreement together. Publication conversion itself is carried in the
  /// value sent to the center.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard ownsProjectionRegistration(key, in: lane) else { return false }
    return lane.publishDeadlineSource(key, publication: publication(clock: clock, counter: counter))
  }

  // MARK: Clock-refresh ownership
  //
  // UTC is the normative external projection a lane carries across an awake
  // clock correction or a sleep resume. These forms make that projection a
  // typed part of the transition rather than requiring every composition to
  // supply the correct `DeepClockRefreshRepublish` closure. They still do not
  // mutate UTC deadlines: only the queue's currently projected Boot window is
  // republished, inside the same clock snapshot and lane serialization as the
  // lane-owned republication and comparator repair.

  /// Refresh the lane and this queue's Boot projection after a clock
  /// publication has already become process-visible. The refresh uses the
  /// time page owner's kernel snapshot, republishes the UTC projection before
  /// the one comparator repair and reports false publication evidence when
  /// `key` is not this lane's live identity-carrying Boot registration.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func refreshLaneAfterClockPublication<Hardware: DeepDeadlineTimerHardware>(
    clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware
  ) -> DeepLaneClockRefresh? {
    deepRefreshLaneAfterClockPublication(
      clock: clock, lane: &lane, hardware: &hardware,
      republishExternal: { lane, clocks, counter in
        publish(into: &lane, key: key, clock: clocks, counter: counter)
      })
  }

  /// Interrupt-safe form of `refreshLaneAfterClockPublication`. The exact
  /// architecture mask token covers the snapshot read, UTC republication and
  /// comparator program and is restored once on every outcome.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func refreshLaneAfterClockPublicationInterrupts<Hardware: DeepDeadlineTimerHardware>(
    clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepLaneClockRefresh? {
    let ticket = mask()
    defer { restore(ticket) }
    return refreshLaneAfterClockPublication(
      clock: clock, into: &lane, key: key, hardware: &hardware)
  }

  /// Shared implementation of the typed awake UTC transitions. `ClockUpdate`
  /// also carries suspend/resume, so this implementation remains private:
  /// public entry points name only the three transitions whose projections
  /// can be repaired while the clock is awake.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  private func applyAwakeClockTransitionAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
    _ change: ClockUpdate, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy resource: UInt64
  ) -> DeepClockLaneTransition {
    let counter = hardware.readCounter()
    guard clock.update(change, counter: counter, authorizedBy: resource) else { return .rejected }
    guard let refresh = refreshLaneAfterClockPublication(
      clock: clock, into: &lane, key: key, hardware: &hardware)
    else { return .snapshotUnavailable }
    return .applied(refresh)
  }

  /// Step UTC through the Clock resource, then refresh this queue's Boot
  /// projection and the lane comparator from exactly the published snapshot.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func stepUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64
  ) -> DeepClockLaneTransition {
    applyAwakeClockTransitionAndRefreshLane(
      .stepUTC(utc), clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Apply a bounded UTC slew and refresh the projection/comparator pair.
  /// The rate budget itself remains enforced by the published clock.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func slewUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64
  ) -> DeepClockLaneTransition {
    applyAwakeClockTransitionAndRefreshLane(
      .slewUTC(ns), clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Schedule a leap-second smear and refresh the projection/comparator pair.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func leapUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64
  ) -> DeepClockLaneTransition {
    applyAwakeClockTransitionAndRefreshLane(
      .leap(leap, startingAtBoot: start), clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Interrupt-safe form of `stepUTCAndRefreshLane`. Masking begins before
  /// the first counter or hardware access and covers publication, UTC
  /// projection repair and the architectural program, including rejection.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func stepUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockLaneTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return stepUTCAndRefreshLane(
      to: utc, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Interrupt-safe form of `slewUTCAndRefreshLane` with the same exact-token
  /// masking contract.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func slewUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockLaneTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return slewUTCAndRefreshLane(
      by: ns, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Interrupt-safe form of `leapUTCAndRefreshLane` with the same exact-token
  /// masking contract.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func leapUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockLaneTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return leapUTCAndRefreshLane(
      leap, startingAtBoot: start, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource)
  }

  /// Publish resume, discard the lane's pre-sleep comparator epoch, refresh
  /// this UTC projection and program the architectural comparator in the new
  /// epoch. A UTC deadline that passed while the machine slept therefore
  /// becomes immediate fire evidence rather than remaining at its pre-sleep
  /// compare word.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func resumeClockAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64
  ) -> DeepSleepClockTransition {
    let counter = hardware.readCounter()
    guard clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
    else { return .rejected }
    lane.noteComparatorHardwareLost()
    guard let refresh = refreshLaneAfterClockPublication(
      clock: clock, into: &lane, key: key, hardware: &hardware)
    else { return .snapshotUnavailable }
    return .resumed(refresh)
  }

  /// Interrupt-safe form of `resumeClockAndRefreshLane` with the exact-token
  /// masking contract of the other clock-transition forms.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func resumeClockAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepSleepClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return resumeClockAndRefreshLane(
      sleptNS: sleptNS, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: powerResource)
  }

  /// Serve one target CPU's machine clock-refresh ticket with this queue's
  /// projection included. Acknowledgment is attempted only after the lane and
  /// UTC Boot projection have been refreshed and the comparator repaired; a
  /// wrong Boot registration is fail-closed publication evidence inside the
  /// refresh, never completion evidence.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockRefresh<Hardware: DeepDeadlineTimerHardware>(
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous
  ) -> DeepClockRefreshOutcome {
    guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
    guard let refresh = refreshLaneAfterClockPublication(
      clock: clock, into: &lane, key: key, hardware: &hardware)
    else { return .snapshotUnavailable(ticket: ticket) }
    guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
    else { return .superseded(ticket: ticket, refresh: refresh) }
    return .acknowledged(ticket: ticket, refresh: refresh)
  }

  /// Interrupt-safe target-CPU clock-refresh service with this UTC projection
  /// included inside the same masked critical section.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockRefreshOutcome {
    let ticket = mask()
    defer { restore(ticket) }
    return serveClockRefresh(
      on: cpu, clock: clock, into: &lane, key: key, hardware: &hardware,
      rendezvous: rendezvous)
  }

  /// Serve one target CPU's sleep-resume refresh with this UTC projection
  /// included. The pre-sleep comparator-program belief is discarded before
  /// the resumed snapshot is read, even when the ticket is later superseded.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockResumeRefresh<Hardware: DeepDeadlineTimerHardware>(
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous
  ) -> DeepClockRefreshOutcome {
    guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
    lane.noteComparatorHardwareLost()
    guard let refresh = refreshLaneAfterClockPublication(
      clock: clock, into: &lane, key: key, hardware: &hardware)
    else { return .snapshotUnavailable(ticket: ticket) }
    guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
    else { return .superseded(ticket: ticket, refresh: refresh) }
    return .acknowledged(ticket: ticket, refresh: refresh)
  }

  /// Interrupt-safe target-CPU sleep-resume service with this UTC projection
  /// included inside the same masked critical section.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  public func serveClockResumeRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
    on cpu: Int, clock: borrowing DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepClockRefreshOutcome {
    let ticket = mask()
    defer { restore(ticket) }
    return serveClockResumeRefresh(
      on: cpu, clock: clock, into: &lane, key: key, hardware: &hardware,
      rendezvous: rendezvous)
  }

  // MARK: Machine-transition initiation

  /// Shared typed implementation of an awake machine clock transition over an
  /// explicit pre-admission target list. The closure publishes this queue's
  /// own Boot projection for the initiating lane; each remote CPU remains
  /// responsible for serving the generation with its own UTC queue.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe private func applyAwakeMachineTransition<Hardware: DeepDeadlineTimerHardware>(
    _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe deepApplyAwakeClockTransitionMachine(
      change, clock: &clock, lane: &lane, hardware: &hardware,
      authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick,
      republishExternal: { refreshingLane, clocks, counter in
        publish(into: &refreshingLane, key: key, clock: clocks, counter: counter)
      })
  }

  /// Shared typed implementation of an awake machine clock transition whose
  /// targets are exactly the admitted CPUs currently participating in the
  /// machine clock epoch.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe private func applyAwakeMachineTransitionEpoch<Hardware: DeepDeadlineTimerHardware>(
    _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe deepApplyAwakeClockTransitionMachineEpoch(
      change, clock: &clock, lane: &lane, hardware: &hardware,
      authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick,
      republishExternal: { refreshingLane, clocks, counter in
        publish(into: &refreshingLane, key: key, clock: clocks, counter: counter)
      })
  }

  /// Step UTC machine-wide over an explicit pre-admission target list while
  /// refreshing this queue's initiating-lane Boot projection inside the same
  /// publication/rendezvous serialization. Remote CPUs still acknowledge only
  /// after their own typed UTC target service repairs their own projection.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func stepUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransition(
      .stepUTC(utc), clock: &clock, lane: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Machine-wide explicit-target UTC slew form of `stepUTCAndRefreshMachine`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func slewUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransition(
      .slewUTC(ns), clock: &clock, lane: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Machine-wide explicit-target leap-smear form of
  /// `stepUTCAndRefreshMachine`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func leapUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransition(
      .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Publish one sleep resume machine-wide over an explicit pre-admission
  /// target list and refresh this queue's initiating-lane projection in the
  /// new epoch before the local comparator program. The lane's pre-sleep
  /// comparator belief is discarded by the machine composition itself.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func resumeClockAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe deepResumeClockAndRefreshMachine(
      sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
      authorizedBy: powerResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick,
      republishExternal: { refreshingLane, clocks, counter in
        publish(into: &refreshingLane, key: key, clock: clocks, counter: counter)
      })
  }

  /// Interrupt-safe explicit-target machine UTC step. The mask begins before
  /// the first counter sample and covers publication, this projection's
  /// repair, local comparator programming and delivery acceptance.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func stepUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe stepUTCAndRefreshMachine(
      to: utc, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Interrupt-safe explicit-target machine UTC slew with the exact-token
  /// masking contract of `stepUTCAndRefreshMachineInterrupts`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func slewUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe slewUTCAndRefreshMachine(
      by: ns, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Interrupt-safe explicit-target machine leap-smear transition with the
  /// exact-token masking contract of `stepUTCAndRefreshMachineInterrupts`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func leapUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe leapUTCAndRefreshMachine(
      leap, startingAtBoot: start, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Interrupt-safe explicit-target machine resume. Masking covers the
  /// counter sample, resumed publication, comparator-epoch discard, UTC
  /// projection repair, architectural programming and delivery acceptance.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func resumeClockAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
    kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe resumeClockAndRefreshMachine(
      sleptNS: sleptNS, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: powerResource, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, targets: targets, kick: kick)
  }

  /// Step UTC machine-wide to exactly the admitted refresh participants while
  /// refreshing this queue's initiating-lane Boot projection inside the same
  /// publication/rendezvous serialization. This is the ordinary machine form:
  /// epoch admission owns target selection, while explicit targets remain only
  /// for pre-admission boot composition.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func stepUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransitionEpoch(
      .stepUTC(utc), clock: &clock, lane: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Machine epoch-owned UTC slew form of `stepUTCAndRefreshMachineEpoch`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func slewUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransitionEpoch(
      .slewUTC(ns), clock: &clock, lane: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Machine epoch-owned leap-smear form of `stepUTCAndRefreshMachineEpoch`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func leapUTCAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe applyAwakeMachineTransitionEpoch(
      .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource, admission: admission,
      rendezvous: rendezvous, initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Publish one sleep resume to exactly the admitted refresh participants
  /// and refresh this queue's initiating-lane Boot projection before the
  /// local comparator program in the resumed epoch.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func resumeClockAndRefreshMachineEpoch<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool
  ) -> DeepMachineClockTransition {
    unsafe deepResumeClockAndRefreshMachineEpoch(
      sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
      authorizedBy: powerResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick,
      republishExternal: { refreshingLane, clocks, counter in
        publish(into: &refreshingLane, key: key, clock: clocks, counter: counter)
      })
  }

  /// Interrupt-safe machine epoch-owned UTC step. Masking begins before the
  /// first counter sample and covers admission target capture, publication,
  /// this projection's repair, comparator programming and delivery acceptance.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func stepUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
    to utc: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe stepUTCAndRefreshMachineEpoch(
      to: utc, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Interrupt-safe machine epoch-owned UTC slew with the exact-token masking
  /// contract of `stepUTCAndRefreshMachineEpochInterrupts`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func slewUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
    by ns: Int64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe slewUTCAndRefreshMachineEpoch(
      by: ns, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: clockResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Interrupt-safe machine epoch-owned leap-smear transition with the
  /// exact-token masking contract of `stepUTCAndRefreshMachineEpochInterrupts`.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func leapUTCAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ leap: LeapSecond, startingAtBoot start: UInt64,
    clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy clockResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe leapUTCAndRefreshMachineEpoch(
      leap, startingAtBoot: start, clock: &clock, into: &lane, key: key,
      hardware: &hardware, authorizedBy: clockResource, admission: admission,
      rendezvous: rendezvous, initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Interrupt-safe machine epoch-owned resume. Masking covers the counter
  /// sample, resumed publication, comparator-epoch discard, projection repair,
  /// architectural programming and admission-selected delivery acceptance.
  @available(macOS 15, *)
  @_semantics("tarwin.context.any")
  @unsafe public func resumeClockAndRefreshMachineEpochInterrupts<Hardware: DeepDeadlineTimerHardware>(
    sleptNS: UInt64, clock: inout DeepTimePageClock, into lane: inout DeepTimerLane,
    key: DeepDeadlineKey, hardware: inout Hardware, authorizedBy powerResource: UInt64,
    admission: borrowing DeepMachineClockAdmission,
    rendezvous: borrowing DeepClockRefreshRendezvous,
    initiatingCpu: Int, kick: (Int, UInt64) -> Bool,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepMachineClockTransition {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe resumeClockAndRefreshMachineEpoch(
      sleptNS: sleptNS, clock: &clock, into: &lane, key: key, hardware: &hardware,
      authorizedBy: powerResource, admission: admission, rendezvous: rendezvous,
      initiatingCpu: initiatingCpu, kick: kick)
  }

  /// Arm a one-shot wall-clock timer. Arming fails while UTC is unavailable;
  /// wall-clock time before the first UTC publication is not estimated.
  @_semantics("tarwin.context.any")
  public mutating func arm(
    deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    return timers.arm(
      deadline: deadlineUTC, at: now, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Arm a periodic wall-clock timer with exact phase
  /// `firstUTC + n * period`. Missed periods collapse in `OneShotTimers`;
  /// they never become an interrupt-time loop here.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    firstUTC: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    return timers.armPeriodic(
      first: firstUTC, period: period, at: now, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
  }

  /// Change a live one-shot UTC deadline without consuming another slot or
  /// invalidating its cancellation key.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearm(
    _ key: TimerKey, deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    return timers.rearm(
      key, deadline: deadlineUTC, at: now, tolerance: tolerance, slack: slack,
      wakeSource: wakeSource)
  }

  /// Replace a live arming with a periodic UTC phase while preserving the
  /// timer object identity and, unless explicitly changed, its wake mark.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearmPeriodic(
    _ key: TimerKey, firstUTC: UInt64, period: UInt64, clock: SystemClocks,
    counter: UInt64, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    return timers.rearmPeriodic(
      key, first: firstUTC, period: period, at: now, tolerance: tolerance,
      slack: slack, wakeSource: wakeSource)
  }

  /// Cancel a live UTC timer. A reused or foreign key fails inside
  /// `OneShotTimers`; the projection owner republishes after this mutation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancel(_ key: TimerKey) -> Bool {
    timers.cancel(key)
  }

  /// Change only the timer's system-wake mark. The queue-wide capability and
  /// the per-timer mark both remain required.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setWakeSource(_ key: TimerKey, _ marked: Bool) -> Bool {
    timers.setWakeSource(key, marked)
  }

  /// Read the per-timer system-wake mark without exposing queue storage.
  /// Migration and sleep composition use this as evidence; changing the mark
  /// remains a serialized mutation.
  @_semantics("tarwin.context.any")
  public func isWakeSource(_ key: TimerKey) -> Bool {
    timers.isWakeSource(key)
  }

  /// The earliest-deadline timer's complete pending UTC arming, without
  /// removing it. Migration uses this as preflight evidence under the
  /// serialization joining source and destination.
  @_semantics("tarwin.context.any")
  public func peekEarliestForMigration() -> TimerMigration? {
    timers.peekEarliestForMigration()
  }

  /// Whether this queue can accept `migration` from `source` right now. Both
  /// queues always have the UTC domain and system binding; capacity, a free
  /// generation and wake-source capability remain exact preflight conditions.
  @_semantics("tarwin.context.any")
  public func canAcceptMigration(
    _ migration: TimerMigration, from source: borrowing DeepUTCTimerQueue
  ) -> Bool {
    timers.canAcceptMigration(migration, from: source.timers)
  }

  /// Remove and return the earliest-deadline timer's complete pending UTC
  /// arming. The caller must already have proved destination acceptance and
  /// must import the record before dropping the serialization joining the
  /// queues. A due timer is moved as a due timer, never delivered by migration.
  @_semantics("tarwin.context.any")
  public mutating func takeEarliestForMigration() -> TimerMigration? {
    timers.takeEarliestForMigration()
  }

  /// Insert an exported UTC timer with its exact existing deadline, window
  /// end, periodic phase, cookie and wake mark. No slack is recomputed and no
  /// wall-clock projection rewrites the timer object during ownership transfer.
  @_semantics("tarwin.context.any")
  public mutating func armMigrated(
    _ migration: TimerMigration, from source: borrowing DeepUTCTimerQueue
  ) -> TimerKey? {
    timers.armMigrated(migration, from: source.timers)
  }

  /// Move up to `output.count` UTC timers from `source` into this queue in
  /// deadline order, producing old-key-to-new-key evidence for their owner.
  /// Exact deadlines, already-computed window ends, periodic phases, cookies
  /// and wake marks survive unchanged. Refusal is nondestructive: it is
  /// detected before the export whose acceptance cannot be proved.
  ///
  /// The caller must serialize both queues together and must republish both
  /// queues' Boot projections after the batch. Use `migrateTimersAndPublish`
  /// when the two per-CPU lane registrations are available here; that form
  /// makes the republication part of the same serialized operation.
  // Invariant: writes at most `output.count` entries, each below the buffer's
  // count. The caller of this `@unsafe` function vouches that the whole output
  // buffer is writable and that the two queues are distinct, pinned and
  // serialized together.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimers(
    from source: inout DeepUTCTimerQueue,
    into output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationBatch {
    var written = 0
    var refused = false
    migration: while written < output.count {
      guard let preview = source.peekEarliestForMigration() else { break migration }
      guard canAcceptMigration(preview, from: source) else {
        refused = true
        break migration
      }
      guard let record = source.takeEarliestForMigration(),
        let destination = armMigrated(record, from: source)
      else {
        refused = true
        break migration
      }
      unsafe output[written] = DeepUTCTimerMigrationEntry(
        cookie: record.cookie, source: record.key, destination: destination)
      written += 1
    }
    return DeepUTCTimerMigrationBatch(
      moved: written, remaining: source.count, refused: refused)
  }

  /// Move one bounded batch and republish both queue projections through
  /// their owning lanes before returning. Both registrations must be live
  /// Boot-domain sources, and each live registration token must be the
  /// nonzero construction identity of the exact queue it names. They are
  /// validated before any destructive export; after that validation the
  /// serialized republication cannot fail. This method does not write either
  /// architectural comparator: a live source CPU remains responsible for its
  /// own compare, while the destination uses the mutation-and-replan form on
  /// its owning CPU.
  // Invariant: as `migrateTimers`; the two lanes are distinct, pinned and
  // serialized with the two queues.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndPublish(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationBatch {
    guard sourceLane.deadlineSourceDomain(sourceKey) == .boot,
      destinationLane.deadlineSourceDomain(destinationKey) == .boot,
      sourceLane.deadlineSourceToken(sourceKey) == source.queueIdentity,
      destinationLane.deadlineSourceToken(destinationKey) == queueIdentity
    else {
      return DeepUTCTimerMigrationBatch(moved: 0, remaining: source.count, refused: true)
    }
    let batch = unsafe migrateTimers(from: &source, into: output)
    if batch.moved != 0 {
      _ = source.publish(into: &sourceLane, key: sourceKey, clock: clock, counter: counter)
      _ = publish(into: &destinationLane, key: destinationKey, clock: clock, counter: counter)
    }
    return batch
  }

  /// Move one bounded UTC migration batch from a CPU other than either lane
  /// owner and return the exact post-migration comparator evidence for both
  /// owners. UTC deadlines are unchanged; only their Boot projections move.
  /// Both needs are sampled only after those projections are published, so
  /// the source owner can disarm or retain its comparator and the destination
  /// owner can program an earlier window without either foreign CPU writing
  /// architectural hardware.
  // Invariant: as `migrateTimersAndPublish`; both lanes are serialized
  // together for the whole operation.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndRemoteNeed(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationRemote {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, output: output)
    guard batch.moved != 0 else {
      return DeepUTCTimerMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepUTCTimerMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(
        clock: clock, lane: destinationLane, counter: counter))
  }

  /// Move one bounded batch, republish both lanes and reprogram this
  /// destination CPU's comparator before the serialized operation returns.
  /// Only destination hardware is touched: an offline source is disarmed by
  /// the offline transition and a live source CPU repairs its own comparator.
  // Invariant: as `migrateTimersAndPublish`; `hardware` is the destination
  // CPU's comparator under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplan<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepUTCTimerMigrationBatch> {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, output: output)
    let update = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
  }

  /// Move one bounded batch while running on the source CPU, republish both
  /// Boot projections and repair the source comparator before returning. The
  /// source cannot keep a stale program for an exported UTC window while
  /// ownership, projection and hardware state are still serialized. Only
  /// source hardware is touched. The foreign destination owner receives exact
  /// kick evidence when movement occurred; validation failure remains
  /// nondestructive and carries no destination evidence, while the serialized
  /// source lane still repairs comparator state already proven by its
  /// unchanged center.
  // Invariant: as `migrateTimersAndPublish`; `hardware` is the source CPU's
  // comparator under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSource<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationSourceReplan {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, output: output)
    let update = sourceLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepUTCTimerMigrationSourceReplan(
      batch: batch, comparator: update,
      destinationNeed: batch.moved == 0
        ? nil
        : deepRemoteComparatorNeed(clock: clock, lane: destinationLane, counter: counter))
  }

  /// Fold this queue into system-sleep admission. UTC wake sources are one
  /// of the clocks whose deadlines can require the independent wake alarm.
  ///
  /// This raw fold is the owner-internal primitive. A sleep composition that
  /// did not itself prove the projection registration must use the typed
  /// `includeSleepTimers(in:registeredIn:key:clock:counter:)` form below, because
  /// sleep admission cannot depend on a queue merely believed to be the
  /// lane's registered UTC owner.
  @_semantics("tarwin.context.any")
  public func includeSleepTimers(
    in folded: inout SystemSleepTimers, clock: SystemClocks, counter: UInt64
  ) {
    folded.include(timers, clock: clock, counter: counter)
  }

  // MARK: Typed system-sleep evidence
  //
  // System sleep uses owner-authenticated wake marks, never the deadline
  // center's awake projection: the projection deliberately does not say
  // which UTC timer is a wake source. The same identity-carrying Boot
  // registration that protects mutation therefore also protects the sleep
  // fold. A mismatch is fail-closed unavailable wake evidence in the fold,
  // so a caller that nevertheless continues admission reaches
  // `wakeUnavailable` rather than silently dropping a wake obligation.

  /// This queue's exact sleep admission when `key` positively names it as
  /// the lane's registered UTC projection owner. Nil is ownership mismatch,
  /// never admissible evidence.
  @_semantics("tarwin.context.any")
  public func systemSleepAdmission(
    registeredIn lane: borrowing DeepTimerLane, key: DeepDeadlineKey
  ) -> TimerSleepAdmission? {
    guard ownsProjectionRegistration(key, in: lane) else { return nil }
    return timers.systemSleepAdmission
  }

  /// The registered queue's earliest wake-source obligation while preparing
  /// for system sleep. Nil is ownership mismatch; `.none` is positive
  /// evidence that the exact queue has no wake-source obligation.
  @_semantics("tarwin.context.any")
  public func nextWakeForSystemSleep(
    registeredIn lane: borrowing DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64
  ) -> TimerWakePlan? {
    guard ownsProjectionRegistration(key, in: lane) else { return nil }
    return timers.nextWake(clock: clock, counter: counter, preparingSleep: true)
  }

  /// Fold this queue's wake and admission evidence into the machine's
  /// system-sleep obligations. The read is heap-root evidence, never a scan
  /// of timer storage. False means the queue identity, registration token,
  /// lane registration or projection clock meaning did not positively
  /// agree; the fold then carries `.unavailable` wake evidence so ownership
  /// damage cannot be mistaken for an absence of wake timers.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func includeSleepTimers(
    in folded: inout SystemSleepTimers, registeredIn lane: borrowing DeepTimerLane,
    key: DeepDeadlineKey, clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard ownsProjectionRegistration(key, in: lane) else {
      folded.include(wakePlan: .unavailable, admission: .admissible)
      return false
    }
    folded.include(timers, clock: clock, counter: counter)
    return true
  }

  /// Drain due UTC expirations in deadline order, bounded exactly by caller
  /// storage. `TimerExpiration.firedAt` remains UTC, the clock the timer was
  /// armed on. The owner republishes the post-drain projection under the same
  /// lane serialization before reprogramming the comparator.
  // Invariant: writes only below `output.count` through the parent queue;
  // the caller vouches the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    guard let now = clock.read(counter: counter) else { return 0 }
    return unsafe timers.takeExpirationBatch(at: now, into: output)
  }

  /// Drain one bounded UTC batch and immediately republish its post-drain
  /// Boot projection through the lane. This is the external-owner half of a
  /// split comparator interrupt: the lane's begin pass identifies this
  /// queue's registration as the root source, this method drains and
  /// republishes, and the lane's finish pass then programs exactly one
  /// comparator from all post-drain evidence. Nil means `key` is not a live
  /// identity-carrying Boot registration of the lane; in that case nothing
  /// is drained because the composition cannot represent the batch's effect
  /// on the comparator.
  /// After validation the publish itself cannot fail under the lane
  /// serialization required by this package.
  // Invariant: writes only below `output.count` through the parent queue;
  // the caller vouches the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndPublish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard ownsProjectionRegistration(key, in: lane) else { return nil }
    let drained = unsafe takeExpirationBatch(clock: clock, counter: counter, into: output)
    if drained != 0 {
      _ = publish(into: &lane, key: key, clock: clock, counter: counter)
    }
    return drained
  }

  // MARK: Mutation-and-replan composition
  //
  // A UTC arm, rearm or cancellation that ends before the projection is
  // republished and the owning CPU's comparator reprogrammed leaves the
  // lane programmed for a window that no longer exists, or unprogrammed for
  // one that now does. These forms make the queue mutation, the projection
  // publication and the comparator replanning the one serialized operation
  // the lane already requires of its own queues. The registration is
  // validated as a live Boot-domain source whose token is this queue's
  // construction identity before any mutation, so a wrong-lane, wrong-queue
  // or reused key fails closed with the queue untouched; after that
  // validation the serialized publication itself cannot fail.

  /// Arm a one-shot wall-clock timer, republish its projected Boot window
  /// and reprogram the owning CPU's comparator in the one serialized
  /// operation. `comparator` is nil exactly when nothing changed: the key
  /// is not positive key/queue evidence for this queue, or UTC is
  /// unavailable, or the queue is full.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard ownsProjectionRegistration(key, in: lane),
      let armed = arm(
        deadlineUTC: deadlineUTC, clock: clock, counter: counter,
        tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Arm a periodic wall-clock timer, republish and reprogram in the one
  /// serialized operation, exactly as `armAndReplan`.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    firstUTC: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard ownsProjectionRegistration(key, in: lane),
      let armed = armPeriodic(
        firstUTC: firstUTC, period: period, clock: clock, counter: counter,
        tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Change a live one-shot UTC deadline, republish and reprogram in the
  /// one serialized operation. Failure leaves the old projection and the
  /// old comparator belief untouched.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane),
      rearm(
        timer, deadlineUTC: deadlineUTC, clock: clock, counter: counter,
        tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Replace a live arming with a periodic UTC phase, republish and
  /// reprogram in the one serialized operation.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, firstUTC: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane),
      rearmPeriodic(
        timer, firstUTC: firstUTC, period: period, clock: clock, counter: counter,
        tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Cancel a live UTC timer, republish and reprogram in the one serialized
  /// operation. Cancellation of the earliest timer must never leave the CPU
  /// programmed for a wall-clock deadline that no longer exists when a
  /// later one is known.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane), cancel(timer)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Change a UTC timer's wake-source mark, republish and reprogram in one
  /// serialized operation. The mark is sleep policy rather than awake
  /// ordering, but the UTC-to-Boot publication can still carry conversion
  /// uncertainty and a lost owner comparator program must be repaired before
  /// the mutation returns.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane), setWakeSource(timer, marked)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  // MARK: Remote-mutation kick evidence
  //
  // A mutation made while serializing the lane from another CPU cannot use
  // that CPU's interrupt mask as ownership of the lane, and must not write
  // the lane owner's architectural comparator. It still needs the same
  // atomic mutation/projection/evidence edge as a local mutation: dropping
  // the serialization before sampling `deepRemoteComparatorNeed` can make
  // the kick describe a center another mutation has already replaced. These
  // forms validate the identity-carrying Boot registration before touching
  // the queue, publish the exact post-mutation UTC projection and return the owner-kick
  // evidence from that same serialized lane state. The caller must already
  // serialize this queue together with the lane: the lane lock alone does
  // not exclude a drain, rearm or migration of the separate UTC queue. The
  // caller sends the owner's timer kick only when `need.requiresKick` is
  // true.

  @_semantics("tarwin.context.any")
  private mutating func remoteMutationResult<Mutation>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    mutation: Mutation, accepted: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Mutation> {
    guard accepted else { return DeepTimerRemoteResult(mutation: mutation, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(clock: clock, counter: counter),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: mutation, need: published.need)
  }

  /// Arm a one-shot UTC timer from a CPU other than the lane owner and
  /// produce exact post-mutation kick evidence. `need` is nil only when the
  /// registration or arming is refused before queue state changes.
  @_semantics("tarwin.context.any")
  public mutating func armAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: nil, need: nil)
    }
    let armed = arm(
      deadlineUTC: deadlineUTC, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    return remoteMutationResult(
      into: &lane, key: key, mutation: armed, accepted: armed != nil,
      clock: clock, counter: counter)
  }

  /// Arm a periodic UTC timer from a foreign CPU with its projection and
  /// owner-kick evidence serialized with the mutation.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    firstUTC: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: nil, need: nil)
    }
    let armed = armPeriodic(
      firstUTC: firstUTC, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    return remoteMutationResult(
      into: &lane, key: key, mutation: armed, accepted: armed != nil,
      clock: clock, counter: counter)
  }

  /// Rearm a one-shot UTC timer from a foreign CPU. A refused rearm leaves
  /// the old timer and projection untouched and carries no evidence.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: false, need: nil)
    }
    let changed = rearm(
      timer, deadlineUTC: deadlineUTC, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    return remoteMutationResult(
      into: &lane, key: key, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Replace a live UTC arming with a periodic phase from a foreign CPU and
  /// keep the projected center root and comparator belief inside the same
  /// serialized mutation.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, firstUTC: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: false, need: nil)
    }
    let changed = rearmPeriodic(
      timer, firstUTC: firstUTC, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    return remoteMutationResult(
      into: &lane, key: key, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Cancel a UTC timer from a foreign CPU and produce exact post-cancel
  /// evidence. Removing a timer ordinarily does not kick when the owner's
  /// existing program is already earlier; that spare wake replans then.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: false, need: nil)
    }
    let changed = cancel(timer)
    return remoteMutationResult(
      into: &lane, key: key, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  /// Change a UTC timer's wake-source mark from a foreign CPU. The mark is
  /// sleep policy rather than an awake comparator window, but the composite
  /// still republishes and samples evidence atomically so clock conversion
  /// uncertainty or an unprogrammed owner is never hidden.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard ownsProjectionRegistration(key, in: lane) else {
      return DeepTimerRemoteResult(mutation: false, need: nil)
    }
    let changed = setWakeSource(timer, marked)
    return remoteMutationResult(
      into: &lane, key: key, mutation: changed, accepted: changed,
      clock: clock, counter: counter)
  }

  // MARK: Interrupt-safe forms
  //
  // The queue, its lane registration and the lane's comparator are one
  // per-CPU serialization domain shared with comparator-interrupt service.
  // Masking interrupts is the complete same-CPU exclusion for it: each form
  // masks before the queue mutation begins and restores the exact caller
  // token only after the mutation, the projection publication and the
  // comparator program have all completed, including when the mutation
  // itself is refused. An interrupt firing inside an unmasked composition
  // would drain this queue, republish the projection and reprogram the
  // comparator underneath the interrupted mutation, which then resumes
  // with stale state. The unmasked forms remain for callers that already
  // hold outer interrupt exclusion; remote-CPU mutation remains governed
  // by the lane's serialized `AndRemoteNeed` evidence because one CPU's
  // mask never excludes another CPU.

  /// Interrupt-safe form of `armAndReplan`: `mask` runs before the queue
  /// mutation and `restore` runs with the exact ticket only after the
  /// comparator program completes.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armAndReplan(
      into: &lane, key: key, deadlineUTC: deadlineUTC, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `armPeriodicAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    firstUTC: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armPeriodicAndReplan(
      into: &lane, key: key, firstUTC: firstUTC, period: period, clock: clock,
      counter: counter, hardware: &hardware, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmAndReplan` with the same masking contract
  /// as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmAndReplan(
      into: &lane, key: key, timer, deadlineUTC: deadlineUTC, clock: clock,
      counter: counter, hardware: &hardware, tolerance: tolerance, slack: slack,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmPeriodicAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, firstUTC: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmPeriodicAndReplan(
      into: &lane, key: key, timer, firstUTC: firstUTC, period: period,
      clock: clock, counter: counter, hardware: &hardware, tolerance: tolerance,
      slack: slack, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `cancelAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return cancelAndReplan(
      into: &lane, key: key, timer, clock: clock, counter: counter, hardware: &hardware)
  }

  /// Interrupt-safe form of `setWakeSourceAndReplan`. The mask covers the
  /// queue mark, UTC-to-Boot republication and comparator repair even though
  /// the mark itself does not alter awake deadline ordering.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return setWakeSourceAndReplan(
      into: &lane, key: key, timer, marked, clock: clock, counter: counter,
      hardware: &hardware)
  }

  /// Interrupt-safe form of `migrateTimersAndReplan`. The mask covers the
  /// registration validation, every destructive export and import, both
  /// republications and the destination comparator program on the calling
  /// CPU. As with the lane form, masking is only the same-CPU half of
  /// migration serialization: the source queue's CPU is offline or
  /// separately quiescent exactly as the unmasked composition requires.
  // Invariant: as `migrateTimersAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepUTCTimerMigrationBatch> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplan(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, hardware: &hardware, output: output)
  }

  /// Interrupt-safe form of `migrateTimersAndReplanSource`. The mask covers
  /// registration validation, every destructive export and import, both Boot
  /// republications, the source comparator program and destination kick
  /// evidence. Masking is the same-CPU half of migration serialization only:
  /// the destination lane's owner is foreign and receives the returned kick
  /// rather than being controlled by this mask.
  // Invariant: as `migrateTimersAndReplanSource`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSourceInterrupts<
    Hardware: DeepDeadlineTimerHardware
  >(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepUTCTimerMigrationSourceReplan {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplanSource(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, hardware: &hardware, output: output)
  }
}
