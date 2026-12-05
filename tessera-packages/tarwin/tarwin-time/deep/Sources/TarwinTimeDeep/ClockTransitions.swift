import TarwinTime

/// The result of bringing one CPU's timer lane back into agreement with the
/// already published clock snapshot. `publicationsCurrent` is false when the
/// kernel clock itself could not be sampled; in that case the lane has marked
/// its queue evidence unavailable rather than retaining stale concrete
/// deadlines. `comparator` is the exact one-shot hardware state after the
/// refresh.
public struct DeepLaneClockRefresh: Equatable, Sendable {
  public let publicationsCurrent: Bool
  public let comparator: DeepTicklessUpdate

  @_semantics("tarwin.context.any")
  public init(publicationsCurrent: Bool, comparator: DeepTicklessUpdate) {
    self.publicationsCurrent = publicationsCurrent
    self.comparator = comparator
  }
}

/// An awake-clock transition (UTC step, slew or leap smear) applied to the
/// time page and then propagated into one CPU lane.
public enum DeepClockLaneTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the transition.
  case rejected
  /// The page accepted the transition but its writer snapshot could not be
  /// supplied to timer planning. This is explicit evidence loss, not a
  /// dropped reprogramming obligation.
  case snapshotUnavailable
  /// The page was published first and the lane was then refreshed from the
  /// kernel's matching clock snapshot.
  case applied(DeepLaneClockRefresh)
}

/// An awake-clock transition propagated as one machine-wide clock-refresh
/// rendezvous. `complete` and `pending` carry the local lane's exact refresh
/// evidence; remote lane evidence is represented by the rendezvous ticket.
public enum DeepMachineClockTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the transition before any
  /// CPU was asked to refresh.
  case rejected
  /// The initiating CPU, target list or rendezvous CPU table was malformed.
  /// The initiating CPU must be a target for this composition because its
  /// lane evidence is part of the result.
  case invalid
  /// Another clock refresh has not completed or been abandoned.
  case busy
  /// The page accepted the transition but its writer snapshot could not be
  /// supplied to the local lane. No remote delivery is attempted in this
  /// case; the machine owner may repair the evidence path and retry.
  case snapshotUnavailable
  /// The page was published but the rendezvous did not reach a well-defined
  /// start, normally because a remote delivery was refused. `local` is the
  /// local refresh evidence when that CPU had already completed its half.
  case failed(local: DeepLaneClockRefresh?)
  /// Every captured target refreshed through `ticket`.
  case complete(ticket: UInt64, local: DeepLaneClockRefresh)
  /// The publication and local refresh are visible; one or more captured
  /// remote targets still owe `ticket`.
  case pending(ticket: UInt64, local: DeepLaneClockRefresh)
}

/// The target-CPU half of one machine clock-refresh generation. The lane is
/// always refreshed before acknowledgment is attempted; a generation that is
/// superseded while the target runs is explicit uncertainty and is never
/// counted as completion evidence for either generation.
public enum DeepClockRefreshOutcome: Equatable, Sendable {
  /// The CPU has no outstanding unacknowledged refresh request.
  case none
  /// The lane and comparator were refreshed from the published clock and the
  /// exact ticket was accepted as complete by the rendezvous.
  case acknowledged(ticket: UInt64, refresh: DeepLaneClockRefresh)
  /// A refresh is owed, but the time-page owner could not supply its kernel
  /// clock snapshot. The ticket remains unacknowledged so the machine owner
  /// can repair the evidence path rather than dropping the deadline repair.
  case snapshotUnavailable(ticket: UInt64)
  /// The lane and comparator were refreshed, but the ticket sampled at entry
  /// was superseded before acknowledgment. The refresh may correspond to a
  /// newer publication and is not completion evidence; the newest request
  /// must be served again on this CPU.
  case superseded(ticket: UInt64, refresh: DeepLaneClockRefresh)
}

/// Publication of system sleep and disarm of this CPU's architectural
/// comparator. Suspend intentionally does not refresh timer publications:
/// Monotonic is stopped by definition while the system is asleep. Resume is
/// the transition that republishes and reprograms them.
public enum DeepSleepClockTransition: Equatable, Sendable {
  /// Authorization failed or the clock rejected the suspend/resume samples.
  case rejected
  /// The resumed page was published but no kernel snapshot was available
  /// for lane planning.
  case snapshotUnavailable
  /// Sleep was published and the comparator program, if one existed, was
  /// cancelled before the counter epoch could be lost.
  case suspended(comparatorDisarmed: Bool)
  /// Resume was published first; the old comparator epoch was then discarded
  /// and the lane was republished/reprogrammed in the new epoch.
  case resumed(DeepLaneClockRefresh)
}

/// Re-establish one lane after any awake clock publication has become
/// visible to processes. The function deliberately reads the kernel snapshot
/// through the time page owner rather than a separately cached clock copy:
/// timer conversion and user-visible time are then the same clock state.
///
/// This helper is also the per-CPU half used for remote CPUs after a UTC
/// step, slew or leap smear. Invoke it under the lane serialization on the
/// CPU that owns `lane` and `hardware`; only that CPU may program its
/// architectural comparator.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublication<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware
) -> DeepLaneClockRefresh? {
  let counter = hardware.readCounter()
  return clock.withKernelClocks(counter: counter) { clocks, counter in
    let publications = lane.refreshPublications(clock: clocks, counter: counter)
    let update = lane.replanComparator(clock: clocks, hardware: &hardware)
    return DeepLaneClockRefresh(publicationsCurrent: publications, comparator: update)
  }
}

@available(macOS 15, *)
@_semantics("tarwin.context.any")
private func deepApplyAwakeClockTransition<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy resource: UInt64
) -> DeepClockLaneTransition {
  let counter = hardware.readCounter()
  guard clock.update(change, counter: counter, authorizedBy: resource) else { return .rejected }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware)
  else { return .snapshotUnavailable }
  return .applied(refresh)
}

/// Step UTC through the Clock resource, publish the step to every process,
/// then refresh this CPU lane from exactly the published kernel snapshot.
/// UTC timers are represented through their Boot projection, so recomputing
/// every lane publication after a step is mandatory even though Monotonic
/// and Boot themselves did not jump.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

/// Apply a UTC slew and refresh the lane. The parent clock enforces the
/// section 17.1 rate budget; deep composition owns the required timer
/// republication because the Boot projection of every UTC deadline changes
/// continuously while the correction is outstanding.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

/// Schedule one leap-second smear and refresh the lane. Leap smears are a
/// UTC correction window, not a new timer clock: owners keep UTC deadlines
/// in UTC while this lane carries their currently projected Boot windows.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLane<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64
) -> DeepClockLaneTransition {
  deepApplyAwakeClockTransition(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource)
}

// Invariant: `targets` addresses initialized Int elements for its count; the
// rendezvous validates every element again before using it as a CPU index.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe private func deepMachineTargetsIncludeInitiator(
  _ targets: UnsafeBufferPointer<Int>, initiatingCpu: Int
) -> Bool {
  guard let base = targets.baseAddress else { return false }
  for position in 0..<targets.count where unsafe base[position] == initiatingCpu { return true }
  return false
}

/// Apply an awake clock transition once, then rendezvous every captured CPU
/// lane behind that publication. The initiating CPU's lane and hardware are
/// supplied directly because only the current CPU may program its comparator;
/// each remote CPU's execution context serves the request through
/// `deepServeClockRefresh` (or its interrupt-safe form) under its own lane
/// serialization. `kick` is the platform operation that arranges that
/// execution and returns only delivery acceptance.
///
/// This composition deliberately requires the initiating CPU to appear in
/// the target list. Otherwise the function could return local evidence for a
/// lane it had never refreshed, which would be worse than refusing the
/// malformed machine operation before publication.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachine<Hardware: DeepDeadlineTimerHardware>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockTransition {
  guard unsafe deepMachineTargetsIncludeInitiator(targets, initiatingCpu: initiatingCpu)
  else { return .invalid }
  let counter = hardware.readCounter()
  var local: DeepLaneClockRefresh?
  var localSnapshotUnavailable = false
  let start = unsafe rendezvous.beginAfterPublication(
    initiatingCpu: initiatingCpu, targets: targets,
    publish: {
      clock.update(change, counter: counter, authorizedBy: clockResource)
    },
    refreshLocal: { _ in
      guard let refresh = deepRefreshLaneAfterClockPublication(
        clock: clock, lane: &lane, hardware: &hardware)
      else {
        localSnapshotUnavailable = true
        return false
      }
      local = refresh
      return true
    },
    kick: kick)
  switch start {
  case .rejected: return .rejected
  case .invalid: return .invalid
  case .busy: return .busy
  case .failed:
    if localSnapshotUnavailable { return .snapshotUnavailable }
    return .failed(local: local)
  case .complete(let ticket):
    guard let local else { return .failed(local: nil) }
    return .complete(ticket: ticket, local: local)
  case .pending(let ticket):
    guard let local else { return .failed(local: nil) }
    return .pending(ticket: ticket, local: local)
  }
}

/// Step UTC once, publish it to every process and rendezvous every captured
/// CPU lane behind that same publication. UTC timers retain their UTC
/// deadlines; every lane recomputes their Boot projection before its
/// acknowledgment can count toward machine completion.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick)
}

/// Machine-wide UTC slew form of `deepStepUTCAndRefreshMachine`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick)
}

/// Machine-wide leap-smear form of `deepStepUTCAndRefreshMachine`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachine<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachine(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick)
}

/// Serve one target CPU's outstanding machine clock-refresh request. This is
/// the complete remote half of the rendezvous contract: sample the exact owed
/// ticket, refresh this CPU's lane and architectural comparator from the
/// published kernel clock, and only then acknowledge that ticket. A missing
/// clock snapshot is not acknowledged. If abandonment and retry supersede the
/// ticket while this CPU is refreshing, the refresh is returned as explicit
/// uncertainty and the newest ticket remains to be served; neither generation
/// may count uncertain evidence. The rendezvous half is constant-cost — one
/// mailbox read and at most one acknowledgment — so service cost remains the
/// owning lane's existing republication and comparator programming cost,
/// never a scan of unrelated CPUs.
///
/// Invoke only on the CPU that owns `lane` and `hardware`, under that lane's
/// serialization and the machine clock serialization `withKernelClocks`
/// requires. `clock` is borrowed because the machine clock owner retains
/// publication ownership while target CPUs consume the already-published
/// snapshot.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockRefresh<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous
) -> DeepClockRefreshOutcome {
  guard let ticket = rendezvous.requestedRefresh(on: cpu) else { return .none }
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware)
  else { return .snapshotUnavailable(ticket: ticket) }
  guard rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
  else { return .superseded(ticket: ticket, refresh: refresh) }
  return .acknowledged(ticket: ticket, refresh: refresh)
}

/// Publish system sleep and cancel this CPU lane's architectural compare.
/// The caller performs this only after due timers have been drained and
/// `deepSleepClockPlan` has admitted the sleep/programmed any independent
/// wake alarm. No lane publication is recomputed here: a suspended clock
/// cannot be sampled, and retaining the queue publications is correct
/// because their source-clock deadlines do not move while asleep.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.suspend(counter: counter, authorizedBy: powerResource) else { return .rejected }
  let disarmed = lane.disarmComparator(hardware: &hardware)
  return .suspended(comparatorDisarmed: disarmed)
}

/// Publish resume with the independent sleep clock's elapsed nanoseconds,
/// discard any belief about the old counter epoch, then republish and
/// reprogram this lane from the new snapshot. The ordering matters: process
/// readers observe the resumed clocks before any CPU programs a compare
/// derived from them, while timer deadlines themselves survive the sleep in
/// their source clocks.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLane<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64
) -> DeepSleepClockTransition {
  let counter = hardware.readCounter()
  guard clock.resume(counter: counter, sleptNS: sleptNS, authorizedBy: powerResource)
  else { return .rejected }
  lane.noteComparatorHardwareLost()
  guard let refresh = deepRefreshLaneAfterClockPublication(
    clock: clock, lane: &lane, hardware: &hardware)
  else { return .snapshotUnavailable }
  return .resumed(refresh)
}

// MARK: Interrupt-safe forms
//
// Clock publication, lane publication refresh and comparator programming are
// one same-CPU critical section. Masking must begin before the first counter
// or hardware access: a comparator interrupt inside the transition could
// otherwise drain, republish and reprogram the lane underneath it, after
// which the transition would resume with stale lane and comparator state.
// Each form restores the exact caller token once, including when resource
// authorization or the clock transition itself is rejected.

/// Interrupt-safe form of `deepRefreshLaneAfterClockPublication`. The center
/// sample, fire-now decision and architectural program are inside the masked
/// section, and the exact ticket is restored after all hardware access ends.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepRefreshLaneAfterClockPublicationInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepLaneClockRefresh? {
  let ticket = mask()
  defer { restore(ticket) }
  return deepRefreshLaneAfterClockPublication(clock: clock, lane: &lane, hardware: &hardware)
}

/// Interrupt-safe target-CPU clock-refresh service. Masking begins before
/// the owed ticket is sampled and covers counter sampling, lane publication
/// repair, architectural programming and acknowledgment, so a comparator
/// interrupt on the target CPU cannot split service of one generation. The
/// exact token is restored once even when there is no request or the ticket
/// was superseded.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepServeClockRefreshInterrupts<Hardware: DeepDeadlineTimerHardware>(
  on cpu: Int, clock: borrowing DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, rendezvous: borrowing DeepClockRefreshRendezvous,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockRefreshOutcome {
  let interruptTicket = mask()
  defer { restore(interruptTicket) }
  return deepServeClockRefresh(
    on: cpu, clock: clock, lane: &lane, hardware: &hardware, rendezvous: rendezvous)
}

/// Interrupt-safe UTC step composition. Publication of the step, every lane
/// publication repair and the comparator program are one masked operation;
/// rejection still restores the exact token exactly once.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepStepUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepStepUTCAndRefreshLane(
    to: utc, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe UTC slew composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSlewUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSlewUTCAndRefreshLane(
    by: ns, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe leap-smear composition with the same masking contract as
/// `deepStepUTCAndRefreshLaneInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepLeapUTCAndRefreshLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepClockLaneTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepLeapUTCAndRefreshLane(
    leap, startingAtBoot: start, clock: &clock, lane: &lane,
    hardware: &hardware, authorizedBy: clockResource)
}

/// Interrupt-safe machine transition composition. Masking covers the counter
/// sample, clock publication, local lane refresh and delivery-acceptance
/// loop so a local comparator interrupt cannot split the transition and
/// reprogram from a partially observed lane state. Remote CPUs still perform
/// their own lane masking inside the refresh they acknowledge; their work is
/// asynchronous completion evidence, not part of this same-CPU critical
/// section. The exact token is restored once on every outcome.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepApplyAwakeClockTransitionMachineInterrupts<
  Hardware: DeepDeadlineTimerHardware
>(
  _ change: ClockUpdate, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return unsafe deepApplyAwakeClockTransitionMachine(
    change, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick)
}

/// Interrupt-safe machine UTC step with the same masking contract as
/// `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepStepUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  to utc: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .stepUTC(utc), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    mask: mask, restore: restore)
}

/// Interrupt-safe machine UTC slew with the same masking contract as
/// `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepSlewUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  by ns: Int64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .slewUTC(ns), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    mask: mask, restore: restore)
}

/// Interrupt-safe machine leap-smear transition with the same masking
/// contract as `deepApplyAwakeClockTransitionMachineInterrupts`.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
@unsafe public func deepLeapUTCAndRefreshMachineInterrupts<Hardware: DeepDeadlineTimerHardware>(
  _ leap: LeapSecond, startingAtBoot start: UInt64, clock: inout DeepTimePageClock,
  lane: inout DeepTimerLane, hardware: inout Hardware, authorizedBy clockResource: UInt64,
  rendezvous: borrowing DeepClockRefreshRendezvous,
  initiatingCpu: Int, targets: UnsafeBufferPointer<Int>,
  kick: (Int, UInt64) -> Bool,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepMachineClockTransition {
  unsafe deepApplyAwakeClockTransitionMachineInterrupts(
    .leap(leap, startingAtBoot: start), clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: clockResource, rendezvous: rendezvous,
    initiatingCpu: initiatingCpu, targets: targets, kick: kick,
    mask: mask, restore: restore)
}

/// Interrupt-safe suspend composition. The clock publication and comparator
/// disarm cannot be split by a comparator interrupt on the CPU going to
/// sleep; the exact token is restored even when power authorization fails.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepSuspendClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepSuspendClockAndLane(
    clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: powerResource)
}

/// Interrupt-safe resume composition. The resumed clock publication, old
/// comparator-epoch discard, lane republication and new architectural program
/// are one masked critical section whose exact token is always restored.
@available(macOS 15, *)
@_semantics("tarwin.context.any")
public func deepResumeClockAndLaneInterrupts<Hardware: DeepDeadlineTimerHardware>(
  sleptNS: UInt64, clock: inout DeepTimePageClock, lane: inout DeepTimerLane,
  hardware: inout Hardware, authorizedBy powerResource: UInt64,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepSleepClockTransition {
  let ticket = mask()
  defer { restore(ticket) }
  return deepResumeClockAndLane(
    sleptNS: sleptNS, clock: &clock, lane: &lane, hardware: &hardware,
    authorizedBy: powerResource)
}
